//! Livros: a leitura do crosspoint-sync, cada tela pronta para o app (`livros.*`).

pub mod cliente;
pub mod contas;
pub mod telas;

pub use cliente::{Falha, Livros};

use std::sync::Arc;
use std::time::Duration;

use base64::Engine;
use chrono::Utc;
use serde_json::{Value, json};

use crate::Estado;
use crate::acesso::Sessao;
use crate::bancos::Erro;
use contas::TZ;

/// Quanto uma tela espera o crosspoint.
const TEMPO_TELA: Duration = Duration::from_secs(5);
/// Quanto o Início espera o card: o crosspoint não pode atrasar o resto.
pub const TEMPO_INICIO: Duration = Duration::from_millis(1500);
/// Quanto uma capa guardada vale.
const VALIDADE_CAPA: Duration = Duration::from_secs(7 * 86400);

fn resposta(r: Result<Value, Falha>) -> Value {
    match r {
        Ok(mut v) => {
            v["situacao"] = json!("ok");
            v
        }
        Err(Falha::SemConta) => json!({"situacao": "sem_conta"}),
        Err(Falha::ForaDoAr) => json!({"situacao": "fora_do_ar"}),
    }
}

/// Um id de documento do crosspoint (hexadecimal, às vezes com `-` ou `_`); nada que mude o caminho.
fn doc_de(a: &Value) -> Result<String, Erro> {
    let doc = a["doc"].as_str().unwrap_or("");
    if doc.is_empty() || doc.len() > 128 || !doc.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_') {
        return Err(Erro::Argumento("doc".into()));
    }
    Ok(doc.to_string())
}

/// O que não é essencial: sem resposta, nulo.
async fn talvez(l: &Livros, u: &str, caminho: &str) -> Value {
    l.pegar(u, caminho, TEMPO_TELA).await.unwrap_or(Value::Null)
}

/// O card do Início de [usuario], em até [tempo]; nulo sem conta ou sem resposta.
pub async fn card(estado: &Arc<Estado>, usuario: &str, espaco: &str, tempo: Duration) -> Value {
    let hoje = contas::hoje_sp(Utc::now());
    let (e, u) = (estado.clone(), usuario.to_string());
    let mut busca = tokio::spawn(async move {
        let l = &e.livros;
        let atividade = format!("stats/activity?tz={TZ}");
        let (p, s, a) = tokio::try_join!(
            l.pegar(&u, "progress", TEMPO_TELA),
            l.pegar(&u, "stats/summary", TEMPO_TELA),
            l.pegar(&u, &atividade, TEMPO_TELA),
        )?;
        Ok::<_, Falha>(telas::inicio(&p, &s, &a, hoje))
    });
    match tokio::time::timeout(tempo, &mut busca).await {
        Ok(Ok(Ok(v))) => v,
        Ok(_) => Value::Null,
        // Atrasado (o crosspoint frio leva ~1 s por pedido): a busca segue e enche o cache; quando chega, o
        // Início é avisado e pede de novo, achando o card pronto.
        Err(_) => {
            let (e, espaco) = (estado.clone(), espaco.to_string());
            tokio::spawn(async move {
                if let Ok(Ok(_)) = busca.await {
                    e.avisos.avisar(&espaco, &["familia"]);
                }
            });
            Value::Null
        }
    }
}

/// A capa de [doc] (`mime`, bytes), guardada por 7 dias; nenhuma quando o livro não tem.
async fn capa(estado: &Estado, usuario: &str, doc: &str) -> Result<Option<(String, Vec<u8>)>, Falha> {
    let l = &estado.livros;
    let arquivo = l.capas.join(usuario).join(doc);
    if let Ok(meta) = std::fs::metadata(&arquivo)
        && meta.modified().ok().and_then(|m| m.elapsed().ok()).is_some_and(|i| i < VALIDADE_CAPA)
        && let Ok(bytes) = std::fs::read(&arquivo)
    {
        return Ok((!bytes.is_empty()).then(|| (mime_de(&bytes), bytes)));
    }
    let progress = l.pegar(usuario, "progress", TEMPO_TELA).await?;
    let livro = contas::livros(&progress).into_iter().find(|b| b.document == doc);
    let mut url = livro.and_then(|b| b.cover_url).filter(|u| !u.is_empty());
    if url.is_none() {
        url = talvez(l, usuario, &format!("documents/{doc}/cover")).await["url"].as_str().map(str::to_string);
    }
    let bytes = match url {
        Some(u) if u.starts_with("https://") || u.starts_with("http://") => {
            let r = estado.cliente.get(&u).timeout(Duration::from_secs(10)).send().await.map_err(|_| Falha::ForaDoAr)?;
            if !r.status().is_success() {
                return Err(Falha::ForaDoAr);
            }
            r.bytes().await.map_err(|_| Falha::ForaDoAr)?.to_vec()
        }
        _ => Vec::new(),
    };
    if std::fs::create_dir_all(arquivo.parent().expect("pasta")).is_ok() {
        let _ = std::fs::write(&arquivo, &bytes);
    }
    Ok((!bytes.is_empty()).then(|| (mime_de(&bytes), bytes)))
}

fn mime_de(b: &[u8]) -> String {
    match b {
        [0x89, b'P', b'N', b'G', ..] => "image/png",
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => "image/webp",
        [b'G', b'I', b'F', ..] => "image/gif",
        _ => "image/jpeg",
    }
    .into()
}

fn b64(b: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(b)
}

/// Os dados dos widgets de [usuario], com a capa do livro atual.
pub async fn widget(estado: &Estado, usuario: &str) -> Value {
    let l = &estado.livros;
    let hoje = contas::hoje_sp(Utc::now());
    let (atividade, metas) = (format!("stats/activity?tz={TZ}"), format!("account/reading-goals?tz={TZ}"));
    let r = async {
        let (p, s, a, m) = tokio::try_join!(
            l.pegar(usuario, "progress", TEMPO_TELA),
            l.pegar(usuario, "stats/summary", TEMPO_TELA),
            l.pegar(usuario, &atividade, TEMPO_TELA),
            async { Ok(talvez(l, usuario, &metas).await) },
        )?;
        let mut v = telas::widget(&p, &s, &a, &m, hoje);
        if let Some(doc) = v["doc"].as_str().map(str::to_string)
            && let Ok(Some((_, bytes))) = capa(estado, usuario, &doc).await
        {
            v["capa_base64"] = json!(b64(&bytes));
        }
        Ok(v)
    };
    resposta(r.await)
}

/// Uma tela de [usuario].
async fn tela(estado: &Estado, usuario: &str, m: &str, a: &Value) -> Result<Result<Value, Falha>, Erro> {
    let l = &estado.livros;
    let agora = Utc::now();
    let hoje = contas::hoje_sp(agora);
    if l.conta(usuario).is_none() {
        return Ok(Err(Falha::SemConta));
    }
    let atividade = format!("stats/activity?tz={TZ}");
    Ok(match m {
        "livros.inicio" => tokio::try_join!(l.pegar(usuario, "progress", TEMPO_TELA), l.pegar(usuario, "stats/summary", TEMPO_TELA), l.pegar(usuario, &atividade, TEMPO_TELA))
            .map(|(p, s, at)| telas::inicio(&p, &s, &at, hoje)),
        "livros.biblioteca" => tokio::try_join!(l.pegar(usuario, "progress", TEMPO_TELA), l.pegar(usuario, "stats/summary", TEMPO_TELA), l.pegar(usuario, &atividade, TEMPO_TELA))
            .map(|(p, s, at)| telas::biblioteca(&p, &s, &at, agora)),
        "livros.livro" => {
            let doc = doc_de(a)?;
            let p = l.pegar(usuario, "progress", TEMPO_TELA).await;
            match p {
                Err(f) => Err(f),
                Ok(p) => {
                    let caminhos = [
                        format!("stats/books/{doc}"),
                        format!("stats/books/{doc}/activity?tz={TZ}"),
                        format!("clippings/{doc}"),
                        format!("documents/{doc}/about"),
                        format!("documents/{doc}/next"),
                    ];
                    let (s, at, g, sobre, prox) = tokio::join!(
                        talvez(l, usuario, &caminhos[0]),
                        talvez(l, usuario, &caminhos[1]),
                        talvez(l, usuario, &caminhos[2]),
                        talvez(l, usuario, &caminhos[3]),
                        talvez(l, usuario, &caminhos[4]),
                    );
                    Ok(telas::livro(&doc, &p, &s, &at, &g, &sobre, &prox, hoje))
                }
            }
        }
        "livros.estatisticas" => {
            let escala = match a["escala"].as_str() {
                Some(e @ ("mes" | "trimestre" | "ano")) => e,
                None => "ano",
                Some(_) => return Err(Erro::Argumento("escala".into())),
            };
            let voltar = a["voltar"].as_i64().unwrap_or(0).clamp(0, 100);
            let metas = format!("account/reading-goals?tz={TZ}");
            let r = tokio::try_join!(
                l.pegar(usuario, "progress", TEMPO_TELA),
                l.pegar(usuario, "stats/summary", TEMPO_TELA),
                l.pegar(usuario, &atividade, TEMPO_TELA),
                async { Ok(talvez(l, usuario, &metas).await) },
            );
            r.map(|(p, s, at, metas)| telas::estatisticas(&p, &s, &at, &metas, escala, voltar, hoje))
        }
        "livros.linha_do_tempo" => {
            let pagina = a["pagina"].as_u64().unwrap_or(0).min(10_000) as usize;
            tokio::try_join!(l.pegar(usuario, "progress", TEMPO_TELA), l.pegar(usuario, &atividade, TEMPO_TELA))
                .map(|(p, at)| telas::linha_do_tempo(&p, &at, pagina, hoje))
        }
        "livros.grifos" => tokio::try_join!(l.pegar(usuario, "progress", TEMPO_TELA), l.pegar(usuario, "clippings", TEMPO_TELA))
            .map(|(p, c)| telas::grifos(&p, &c, hoje)),
        "livros.capa" => {
            let doc = doc_de(a)?;
            capa(estado, usuario, &doc).await.map(|c| match c {
                Some((mime, bytes)) => json!({"mime": mime, "base64": b64(&bytes)}),
                None => json!({"base64": Value::Null}),
            })
        }
        "livros.widget" => return Ok(Ok(widget(estado, usuario).await)),
        _ => return Err(Erro::NaoExiste(m.to_string())),
    })
}

/// Os métodos `livros.*`; `None` para os outros. A conta do sync sai só da sessão.
pub async fn pedido(estado: &Arc<Estado>, sessao: &Sessao, m: &str, a: &Value) -> Option<Result<Value, Erro>> {
    if !m.starts_with("livros.") {
        return None;
    }
    Some(tela(estado, &sessao.usuario, m, a).await.map(|r| match r {
        // O widget já vem com a situação.
        Ok(v) if v.get("situacao").is_some() => v,
        r => resposta(r),
    }))
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::Estado;
    use crate::acesso::{PedidoLogin, Sessao};
    use axum::http::HeaderMap;
    use serde_json::{Value, json};
    use std::sync::Arc;

    /// Um crosspoint falso com uma biblioteca de um livro para `ana-sync` e outra para `bia-sync`; o que não
    /// conhece responde `{}`. `/api/v1/progress` demora [atraso] segundos.
    async fn crosspoint_falso(atraso: u64) -> String {
        let app = axum::Router::new().route(
            "/sync/api/v1/{*resto}",
            axum::routing::get(move |axum::extract::Path(resto): axum::extract::Path<String>, cab: HeaderMap| async move {
                let quem = cab.get("x-auth-user").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
                if resto == "progress" {
                    tokio::time::sleep(std::time::Duration::from_secs(atraso)).await;
                    let titulo = if quem == "ana-sync" { "Livro da Ana" } else { "Livro da Bia" };
                    return axum::Json(json!({"items": [{"document": "d1", "title": titulo, "status": "reading", "percentage": 0.5, "timestamp": 1797800000}]}));
                }
                axum::Json(json!({}))
            }),
        );
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let porta = ouvinte.local_addr().unwrap().port();
        tokio::spawn(async move { axum::serve(ouvinte, app).await.unwrap() });
        format!("http://127.0.0.1:{porta}/sync")
    }

    fn contas(u: &str) -> Option<cliente::Conta> {
        match u {
            "ana" | "bia" => Some(cliente::Conta { usuario: format!("{u}-sync"), chave: "k".into() }),
            _ => None,
        }
    }

    /// `ana` e `bia` dividem `casa`; `cid` não tem conta no sync.
    fn estado(base: &str, dir: &std::path::Path) -> Arc<Estado> {
        crate::bancos::teste::banco_vazio(dir, "casa");
        let auth = crate::acesso::sha256_hex("abc");
        let usuarios = json!({"ana": {"auth": auth, "scopes": ["casa"]}, "bia": {"auth": auth, "scopes": ["casa"]}, "cid": {"auth": auth, "scopes": ["casa"]}});
        std::fs::write(dir.join("usuarios.json"), usuarios.to_string()).unwrap();
        let mut e = Estado::abrir(dir).unwrap();
        e.livros = Livros::com(cliente::Cliente::com_base(base), contas).com_capas(dir.join("capas"));
        Arc::new(e)
    }

    fn sessao(u: &str) -> Sessao {
        Sessao { usuario: u.into(), escopos: vec!["casa".into()] }
    }

    #[tokio::test]
    async fn sem_conta_responde_sem_conta() {
        let dir = tempfile::tempdir().unwrap();
        let e = estado(&crosspoint_falso(0).await, dir.path());
        let v = pedido(&e, &sessao("cid"), "livros.biblioteca", &json!({})).await.unwrap().unwrap();
        assert_eq!(v, json!({"situacao": "sem_conta"}));
    }

    #[tokio::test]
    async fn crosspoint_parado_responde_fora_do_ar() {
        let dir = tempfile::tempdir().unwrap();
        let parado = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let e = estado(&format!("http://127.0.0.1:{parado}/sync"), dir.path());
        let v = pedido(&e, &sessao("ana"), "livros.grifos", &json!({})).await.unwrap().unwrap();
        assert_eq!(v, json!({"situacao": "fora_do_ar"}));
        assert!(pedido(&e, &sessao("ana"), "outra.coisa", &json!({})).await.is_none());
    }

    #[tokio::test]
    async fn inicio_da_familia_sai_sem_livros_quando_crosspoint_demora() {
        let dir = tempfile::tempdir().unwrap();
        let e = estado(&crosspoint_falso(3).await, dir.path());
        let antes = std::time::Instant::now();
        let v = crate::familia::pedido(&e, &sessao("ana"), "familia.inicio", &json!({})).await.unwrap().unwrap();
        assert!(antes.elapsed() < std::time::Duration::from_secs(2), "esperou o crosspoint");
        assert_eq!(v["livros"], Value::Null);
        assert!(v["compras"].is_object());
    }

    #[tokio::test]
    async fn card_atrasado_termina_sozinho_e_avisa_o_inicio() {
        let dir = tempfile::tempdir().unwrap();
        let e = estado(&crosspoint_falso(2).await, dir.path());
        let mut avisos = e.avisos.assinar("casa").unwrap();
        let v = crate::familia::pedido(&e, &sessao("ana"), "familia.inicio", &json!({})).await.unwrap().unwrap();
        assert_eq!(v["livros"], Value::Null);
        // A busca segue sem o Início: quando chega, avisa a família para pedir de novo.
        let aviso = tokio::time::timeout(std::time::Duration::from_secs(4), async {
            loop {
                let m = avisos.recv().await.unwrap();
                if m.contains("familia") {
                    return m;
                }
            }
        })
        .await
        .expect("sem aviso");
        assert!(aviso.contains("mudou"));
        let antes = std::time::Instant::now();
        let v = crate::familia::pedido(&e, &sessao("ana"), "familia.inicio", &json!({})).await.unwrap().unwrap();
        assert_eq!(v["livros"]["livro"]["titulo"], "Livro da Ana");
        assert!(antes.elapsed() < std::time::Duration::from_millis(500), "não veio do cache");
    }

    #[tokio::test]
    async fn inicio_da_familia_traz_o_card() {
        let dir = tempfile::tempdir().unwrap();
        let e = estado(&crosspoint_falso(0).await, dir.path());
        let v = crate::familia::pedido(&e, &sessao("ana"), "familia.inicio", &json!({})).await.unwrap().unwrap();
        assert_eq!(v["livros"]["livro"]["titulo"], "Livro da Ana");
    }

    #[tokio::test]
    async fn cada_um_usa_a_propria_conta() {
        let dir = tempfile::tempdir().unwrap();
        let e = estado(&crosspoint_falso(0).await, dir.path());
        // O argumento não escolhe a conta: só a sessão.
        let a = json!({"usuario": "ana", "conta": "ana-sync"});
        let v = pedido(&e, &sessao("bia"), "livros.biblioteca", &a).await.unwrap().unwrap();
        assert_eq!(v["situacao"], "ok");
        assert_eq!(v["abas"][0]["livros"][0]["titulo"], "Livro da Bia");
    }

    #[tokio::test]
    async fn livro_recusa_doc_estranho() {
        let dir = tempfile::tempdir().unwrap();
        let e = estado(&crosspoint_falso(0).await, dir.path());
        let r = pedido(&e, &sessao("ana"), "livros.livro", &json!({"doc": "../account"})).await.unwrap();
        assert!(r.is_err());
    }

    #[tokio::test]
    async fn rota_do_widget_pede_sessao() {
        let dir = tempfile::tempdir().unwrap();
        let e = estado(&crosspoint_falso(0).await, dir.path());
        let token = e
            .acesso
            .login(&PedidoLogin { user: Some("ana".into()), auth: Some("abc".into()), device: Some("app".into()), password: None }, "127.0.0.1")
            .unwrap()
            .token;
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", ouvinte.local_addr().unwrap());
        tokio::spawn(crate::servir(ouvinte, e));
        let http = reqwest::Client::new();
        let sem = http.get(format!("{base}/v1/livros/widget")).send().await.unwrap();
        assert_eq!(sem.status(), 401);
        let com = http.get(format!("{base}/v1/livros/widget")).bearer_auth(&token).send().await.unwrap();
        assert_eq!(com.status(), 200);
        let v: Value = com.json().await.unwrap();
        assert_eq!(v["titulo"], "Livro da Ana");
        assert_eq!(v["situacao"], "ok");
    }
}
