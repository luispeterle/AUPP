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

/// Quantos livros cabem num pedido de `stats/activity/books` (`MAX_ACTIVITY_BOOKS`).
/// `progress`, `stats/summary` e `stats/activity`. O resumo já soma o tempo de todos os aparelhos, Kindle e X3.
async fn base(l: &Livros, u: &str) -> Result<(Value, Value, Value), Falha> {
    let atividade = format!("stats/activity?tz={TZ}");
    let r = tokio::try_join!(l.pegar(u, "progress", TEMPO_TELA), l.pegar(u, "stats/summary", TEMPO_TELA), l.pegar(u, &atividade, TEMPO_TELA),)?;
    Ok(r)
}

/// O card do Início de [usuario], em até [tempo]; nulo sem conta ou sem resposta.
pub async fn card(estado: &Arc<Estado>, usuario: &str, espaco: &str, tempo: Duration) -> Value {
    let hoje = contas::hoje_sp(Utc::now());
    let (e, u) = (estado.clone(), usuario.to_string());
    let mut busca = tokio::spawn(async move {
        let (p, s, a) = base(&e.livros, &u).await?;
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
    let metas = format!("account/reading-goals?tz={TZ}");
    let r = async {
        let ((p, s, a), m) = tokio::try_join!(base(l, usuario), async { Ok(talvez(l, usuario, &metas).await) })?;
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
        "livros.inicio" => base(l, usuario).await.map(|(p, s, at)| telas::inicio(&p, &s, &at, hoje)),
        "livros.biblioteca" => base(l, usuario).await.map(|(p, s, at)| telas::biblioteca(&p, &s, &at, agora)),
        "livros.livro" => {
            let doc = doc_de(a)?;
            let p = l.pegar(usuario, "progress", TEMPO_TELA).await;
            match p {
                Err(f) => Err(f),
                Ok(p) => {
                    let caminhos = [
                        format!("stats/books/{doc}"),
                        format!("stats/sessions/export?tz={TZ}"),
                        format!("stats/books/{doc}/activity?tz={TZ}"),
                        format!("clippings/{doc}"),
                        format!("documents/{doc}/about"),
                        format!("documents/{doc}/next"),
                    ];
                    // As sessões do X3 só estão no export; sem ele, o livro sai só com as do Kindle.
                    let (s, export, at, g, sobre, prox) = tokio::join!(
                        talvez(l, usuario, &caminhos[0]),
                        async { l.pegar_texto(usuario, &caminhos[1], TEMPO_TELA).await.unwrap_or_default() },
                        talvez(l, usuario, &caminhos[2]),
                        talvez(l, usuario, &caminhos[3]),
                        talvez(l, usuario, &caminhos[4]),
                        talvez(l, usuario, &caminhos[5]),
                    );
                    let sessoes = contas::sessoes_do_export(&export);
                    Ok(telas::livro(&doc, &p, &s, &at, &g, &sobre, &prox, &sessoes, hoje))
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
            base(l, usuario).await.map(|(p, s, at)| telas::estatisticas(&p, &s, &at, escala, voltar, hoje))
        }
        "livros.dia" => {
            let d = match a["dia"].as_str() {
                None => hoje,
                Some(s) => contas::dia(s)
                    .filter(|d| *d <= hoje && *d >= hoje - chrono::Duration::days(3650))
                    .ok_or_else(|| Erro::Argumento("dia".into()))?,
            };
            // As sessões medidas (X3) são só um extra: sem elas, o dia sai sem os horários.
            let export = format!("stats/sessions/export?tz={TZ}");
            let r = tokio::try_join!(base(l, usuario), async { Ok(l.pegar_texto(usuario, &export, TEMPO_TELA).await.unwrap_or_default()) });
            match r {
                Err(f) => Err(f),
                Ok(((p, s, at), export)) => {
                    let sessoes = contas::sessoes_do_export(&export);
                    let docs = telas::docs_do_dia(&p, &at, &sessoes, d);
                    let por_livro = if docs.is_empty() {
                        Value::Null
                    } else {
                        talvez(l, usuario, &format!("stats/activity/books?documents={}&tz={TZ}", docs.join(","))).await
                    };
                    Ok(telas::resumo_do_dia(&p, &s, &at, &por_livro, &sessoes, d, hoje))
                }
            }
        }
        "livros.compartilhar" => {
            let periodo = match a["periodo"].as_str() {
                Some(p @ ("semana" | "mes" | "ano")) => p,
                None => "ano",
                Some(_) => return Err(Erro::Argumento("periodo".into())),
            };
            let voltar = a["voltar"].as_i64().unwrap_or(0).clamp(0, 100);
            base(l, usuario).await.map(|(p, s, at)| telas::compartilhar(&p, &s, &at, periodo, voltar, hoje))
        }
        "livros.linha_do_tempo" => {
            let pagina = a["pagina"].as_u64().unwrap_or(0).min(10_000) as usize;
            match tokio::try_join!(l.pegar(usuario, "progress", TEMPO_TELA), l.pegar(usuario, &atividade, TEMPO_TELA)) {
                Err(f) => Err(f),
                Ok((p, at)) => {
                    // O tempo de cada livro em cada dia (Kindle e X3) é um extra: sem ele, os eventos saem sem tempo.
                    let docs = telas::docs_da_atividade(&p, &at);
                    let por_livro = if docs.is_empty() {
                        Value::Null
                    } else {
                        talvez(l, usuario, &format!("stats/activity/books?documents={}&tz={TZ}", docs.join(","))).await
                    };
                    Ok(telas::linha_do_tempo(&p, &at, &por_livro, pagina, hoje))
                }
            }
        }
        "livros.grifos" => {
            tokio::try_join!(l.pegar(usuario, "progress", TEMPO_TELA), l.pegar(usuario, "clippings", TEMPO_TELA)).map(|(p, c)| telas::grifos(&p, &c, hoje))
        }
        "livros.capa" => {
            let doc = doc_de(a)?;
            capa(estado, usuario, &doc).await.map(|c| match c {
                Some((mime, bytes)) => json!({"mime": mime, "base64": b64(&bytes)}),
                None => json!({"base64": Value::Null}),
            })
        }
        "livros.widget" => return Ok(Ok(widget(estado, usuario).await)),
        _ => return editar(l, usuario, m, a).await,
    })
}

fn texto_de(a: &Value, campo: &str) -> Result<String, Erro> {
    match a[campo].as_str().map(str::trim) {
        Some(t) if !t.is_empty() && t.chars().count() <= 500 => Ok(t.to_string()),
        _ => Err(Erro::Argumento(campo.into())),
    }
}

/// O id de um grifo: texto ou número, como veio da lista.
fn grifo_de(a: &Value) -> Result<Value, Erro> {
    match &a["id"] {
        Value::String(s) if !s.is_empty() && s.len() <= 128 => Ok(a["id"].clone()),
        Value::Number(_) => Ok(a["id"].clone()),
        _ => Err(Erro::Argumento("id".into())),
    }
}

/// O grifo [id] de [doc], com todos os campos que o `PUT clippings` pede, ou `None` quando sumiu.
async fn grifo_inteiro(l: &Livros, u: &str, doc: &str, id: &Value) -> Result<Option<Value>, Falha> {
    let mut desde = 0i64;
    for _ in 0..100 {
        let pagina = l.pegar_agora(u, &format!("clippings/{doc}?since={desde}&limit=100"), TEMPO_TELA).await?;
        if let Some(g) = pagina["items"].as_array().into_iter().flatten().find(|g| &g["id"] == id && g["deleted"].as_i64().unwrap_or(0) == 0) {
            let mut g = g.clone();
            if let Some(o) = g.as_object_mut() {
                for k in ["revision", "deleted", "updated_at"] {
                    o.remove(k);
                }
            }
            return Ok(Some(g));
        }
        match pagina["until"].as_i64() {
            Some(ate) if pagina["more"].as_bool() == Some(true) && ate > desde => desde = ate,
            _ => break,
        }
    }
    Ok(None)
}

/// As edições (`livros.status`, `.info`, `.juntar`, `.meta`, `.apagar_grifo`, `.nota_grifo`), pelas rotas que o painel usa.
async fn editar(l: &Livros, u: &str, m: &str, a: &Value) -> Result<Result<Value, Falha>, Erro> {
    use reqwest::Method;
    let (metodo, caminho, corpo) = match m {
        "livros.status" => {
            let status = match &a["status"] {
                Value::Null => Value::Null,
                Value::String(s) => match s.as_str() {
                    "lendo" => json!("reading"),
                    "pausado" => json!("paused"),
                    "terminado" => json!("finished"),
                    "abandonado" => json!("dnf"),
                    _ => return Err(Erro::Argumento("status".into())),
                },
                _ => return Err(Erro::Argumento("status".into())),
            };
            (Method::PUT, format!("documents/{}/status", doc_de(a)?), Some(json!({"status": status})))
        }
        "livros.info" => {
            let doc = doc_de(a)?;
            let mut corpo = json!({"title": texto_de(a, "titulo")?});
            if !a["autor"].is_null() {
                corpo["author"] = match a["autor"].as_str().map(str::trim) {
                    Some("") => Value::Null,
                    _ => json!(texto_de(a, "autor")?),
                };
            }
            (Method::PUT, format!("documents/{doc}/info"), Some(corpo))
        }
        "livros.juntar" => {
            let doc = doc_de(a)?;
            let em = doc_de(&json!({"doc": a["em"]}))?;
            if em == doc {
                return Err(Erro::Argumento("em".into()));
            }
            (Method::POST, "documents/merge".to_string(), Some(json!({"document": doc, "into": em, "stats": true})))
        }
        "livros.meta" => {
            let ano = a["ano"].as_i64().filter(|a| (2000..=9999).contains(a)).ok_or_else(|| Erro::Argumento("ano".into()))?;
            let caminho = format!("account/reading-goals/{ano}?tz={TZ}");
            match &a["alvo"] {
                Value::Null => (Method::DELETE, caminho, None),
                v => {
                    let alvo = v.as_i64().filter(|n| (1..=10_000).contains(n)).ok_or_else(|| Erro::Argumento("alvo".into()))?;
                    (Method::PUT, caminho, Some(json!({"target": alvo})))
                }
            }
        }
        "livros.apagar_grifo" => {
            let doc = doc_de(a)?;
            (Method::PUT, format!("clippings/{doc}"), Some(json!({"items": [{"id": grifo_de(a)?, "deleted": 1}]})))
        }
        "livros.nota_grifo" => {
            let doc = doc_de(a)?;
            let id = grifo_de(a)?;
            let nota = match &a["nota"] {
                Value::Null => None,
                Value::String(n) => Some(n.trim()).filter(|n| !n.is_empty()),
                _ => return Err(Erro::Argumento("nota".into())),
            };
            if nota.is_some_and(|n| n.len() > 4000) {
                return Err(Erro::Argumento("nota".into()));
            }
            let mut grifo = match grifo_inteiro(l, u, &doc, &id).await {
                Ok(Some(g)) => g,
                Ok(None) => return Err(Erro::NaoExiste("grifo".into())),
                Err(f) => return Ok(Err(f)),
            };
            grifo["note"] = json!(nota);
            (Method::PUT, format!("clippings/{doc}"), Some(json!({"items": [grifo]})))
        }
        _ => return Err(Erro::NaoExiste(m.to_string())),
    };
    Ok(l.mudar(u, metodo, &caminho, corpo.as_ref(), TEMPO_TELA).await.map(|_| json!({})))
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
    use crate::acesso::Sessao;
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
                    return axum::Json(
                        json!({"items": [{"document": "d1", "title": titulo, "status": "reading", "percentage": 0.5, "timestamp": 1797800000}]}),
                    );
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
        let auth = |u| crate::acesso::teste::hash(u, "abc");
        let usuarios = json!({"ana": {"auth": auth("ana"), "scopes": ["casa"]}, "bia": {"auth": auth("bia"), "scopes": ["casa"]}, "cid": {"auth": auth("cid"), "scopes": ["casa"]}});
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
        let token = e.acesso.login(&crate::acesso::teste::pedido("ana", "abc"), "127.0.0.1").unwrap().token;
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

    /// Um crosspoint falso que anota cada pedido (`MÉTODO caminho?consulta corpo`); `clippings/d1` tem um grifo.
    async fn crosspoint_que_anota() -> (String, Arc<parking_lot::Mutex<Vec<String>>>) {
        let anotados = Arc::new(parking_lot::Mutex::new(Vec::new()));
        let a = anotados.clone();
        let app = axum::Router::new().route(
            "/sync/api/v1/{*resto}",
            axum::routing::any(move |metodo: axum::http::Method, uri: axum::http::Uri, corpo: String| {
                let a = a.clone();
                async move {
                    let caminho = uri.path_and_query().map(|p| p.as_str()).unwrap_or("").trim_start_matches("/sync/api/v1/").to_string();
                    a.lock().push(format!("{metodo} {caminho} {corpo}").trim_end().to_string());
                    if metodo == axum::http::Method::GET && caminho.starts_with("clippings/d1") {
                        return axum::Json(json!({"more": false, "until": 5, "items": [
                            {"id": "c1", "revision": 9, "spine": 2, "start_page": 1, "end_page": 1, "pages": 300, "start_word": 3, "end_word": 9,
                             "words": 6, "para": 4, "chapter": "Um", "text": "Trecho", "note": null, "color": null, "created_at": 100,
                             "deleted": 0, "updated_at": 101, "layout_signature": "x", "start_offset": 1, "end_offset": 7},
                        ]}));
                    }
                    axum::Json(json!({}))
                }
            }),
        );
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let porta = ouvinte.local_addr().unwrap().port();
        tokio::spawn(async move { axum::serve(ouvinte, app).await.unwrap() });
        (format!("http://127.0.0.1:{porta}/sync"), anotados)
    }

    #[tokio::test]
    async fn edicoes_chegam_ao_crosspoint_como_o_painel_manda() {
        let dir = tempfile::tempdir().unwrap();
        let (base, anotados) = crosspoint_que_anota().await;
        let e = estado(&base, dir.path());
        let ana = sessao("ana");
        let pedir = |m: &'static str, a: Value| {
            let (e, ana) = (e.clone(), ana.clone());
            async move { pedido(&e, &ana, m, &a).await.unwrap() }
        };
        assert_eq!(pedir("livros.status", json!({"doc": "d1", "status": "abandonado"})).await.unwrap()["situacao"], "ok");
        pedir("livros.status", json!({"doc": "d1", "status": null})).await.unwrap();
        pedir("livros.info", json!({"doc": "d1", "titulo": " Título ", "autor": "Autora"})).await.unwrap();
        pedir("livros.juntar", json!({"doc": "d2", "em": "d1"})).await.unwrap();
        pedir("livros.meta", json!({"ano": 2026, "alvo": 12})).await.unwrap();
        pedir("livros.meta", json!({"ano": 2026, "alvo": null})).await.unwrap();
        pedir("livros.apagar_grifo", json!({"doc": "d1", "id": "c1"})).await.unwrap();
        pedir("livros.nota_grifo", json!({"doc": "d1", "id": "c1", "nota": "Lindo"})).await.unwrap();
        let v = anotados.lock().clone();
        assert_eq!(v[0], r#"PUT documents/d1/status {"status":"dnf"}"#);
        assert_eq!(v[1], r#"PUT documents/d1/status {"status":null}"#);
        let corpo = |linha: &str, inicio: &str| -> Value { serde_json::from_str(linha.strip_prefix(inicio).unwrap_or_else(|| panic!("{linha}"))).unwrap() };
        assert_eq!(corpo(&v[2], "PUT documents/d1/info "), json!({"title": "Título", "author": "Autora"}));
        assert_eq!(corpo(&v[3], "POST documents/merge "), json!({"document": "d2", "into": "d1", "stats": true}));
        assert_eq!(v[4], r#"PUT account/reading-goals/2026?tz=180 {"target":12}"#);
        assert_eq!(v[5], "DELETE account/reading-goals/2026?tz=180");
        assert_eq!(corpo(&v[6], "PUT clippings/d1 "), json!({"items": [{"id": "c1", "deleted": 1}]}));
        assert!(v[7].starts_with("GET clippings/d1?"), "{}", v[7]);
        let nota: Value = serde_json::from_str(v[8].trim_start_matches("PUT clippings/d1 ")).unwrap();
        let item = &nota["items"][0];
        assert_eq!(item["note"], "Lindo");
        assert_eq!(item["text"], "Trecho");
        assert_eq!(item["spine"], 2);
        assert!(item.get("revision").is_none() && item.get("deleted").is_none() && item.get("updated_at").is_none());
    }

    #[tokio::test]
    async fn edicao_recusa_valor_estranho_sem_chamar_o_crosspoint() {
        let dir = tempfile::tempdir().unwrap();
        let (base, anotados) = crosspoint_que_anota().await;
        let e = estado(&base, dir.path());
        for (m, a) in [
            ("livros.status", json!({"doc": "d1", "status": "lido"})),
            ("livros.juntar", json!({"doc": "d1", "em": "d1"})),
            ("livros.meta", json!({"ano": 2026, "alvo": 0})),
            ("livros.info", json!({"doc": "d1", "titulo": "  "})),
            ("livros.nota_grifo", json!({"doc": "../x", "id": "c1", "nota": ""})),
            ("livros.compartilhar", json!({"periodo": "dia"})),
        ] {
            assert!(pedido(&e, &sessao("ana"), m, &a).await.unwrap().is_err(), "{m} {a}");
        }
        assert!(anotados.lock().is_empty());
    }

    #[tokio::test]
    async fn depois_de_editar_a_tela_pede_de_novo() {
        let dir = tempfile::tempdir().unwrap();
        let (base, anotados) = crosspoint_que_anota().await;
        let e = estado(&base, dir.path());
        pedido(&e, &sessao("ana"), "livros.grifos", &json!({})).await.unwrap().unwrap();
        pedido(&e, &sessao("ana"), "livros.apagar_grifo", &json!({"doc": "d1", "id": "c1"})).await.unwrap().unwrap();
        pedido(&e, &sessao("ana"), "livros.grifos", &json!({})).await.unwrap().unwrap();
        let grifos = anotados.lock().iter().filter(|l| l.starts_with("GET clippings ") || l.as_str() == "GET clippings").count();
        assert_eq!(grifos, 2, "a memória de 60 s some depois da edição");
    }
}
