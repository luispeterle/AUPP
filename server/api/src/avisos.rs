//! O aviso do dia, pelo ntfy (`ntfy.json` nos segredos: `{"usuário": "https://ntfy.sh/<tópico>"}`, um tópico por
//! pessoa, segredo): de manhã, para cada um, os lembretes do dia que ele vê (dele e os compartilhados) e as contas que
//! vencem hoje no espaço dele. Só os nomes, nunca valor: o texto passa pelo ntfy.sh. Sem nada no dia, sem aviso. Roda
//! pelo agendador (`trabalhos::AVISOS`).

use std::collections::HashMap;

use chrono::NaiveDate;

use crate::Estado;
use crate::bancos::Erro;
use crate::familia::{self, Contexto, lembretes};
use crate::global::GLOBAL;
use crate::recorrentes_gerar::{Padrao, vencem_hoje};

fn lista(nomes: &[String]) -> String {
    match nomes {
        [] => String::new(),
        [um] => um.clone(),
        [resto @ .., ultimo] => format!("{} e {ultimo}", resto.join(", ")),
    }
}

/// O texto do aviso; nenhum sem conta nem lembrete.
pub fn texto(contas: &[String], lembretes: &[String]) -> Option<String> {
    let mut linhas = Vec::new();
    if !contas.is_empty() {
        linhas.push(format!("Vence hoje: {}", lista(contas)));
    }
    match lembretes.len() {
        0 => {}
        1 => linhas.push(format!("Lembrete: {}", lembretes[0])),
        _ => linhas.push(format!("Lembretes: {}", lista(lembretes))),
    }
    (!linhas.is_empty()).then(|| linhas.join("\n"))
}

/// Os tópicos de cada usuário (`ntfy.json`); nenhum sem o arquivo.
pub fn destinos() -> HashMap<String, String> {
    crate::segredos::ler("ntfy.json").and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

/// O texto do dia de [usuario]: os lembretes do espaço da família e as contas do espaço dele (o primeiro escopo).
fn do_dia(estado: &Estado, usuarios: &serde_json::Map<String, serde_json::Value>, usuario: &str, hoje: NaiveDate) -> Result<Option<String>, Erro> {
    let pessoas = familia::familia(usuarios, usuario);
    let mut nomes_lembretes = Vec::new();
    if let Some(espaco) = familia::espaco_da_familia(usuarios, usuario) {
        let todos: Vec<lembretes::Lembrete> = estado.bancos.com(&espaco, |con| familia::ler(con, lembretes::CHAVE))?;
        let ctx = Contexto { usuario: usuario.into(), espaco, pessoas: pessoas.clone(), hoje };
        nomes_lembretes = lembretes::ocorrencias(&todos, &ctx, hoje, hoje).iter().filter_map(|j| j["titulo"].as_str().map(str::to_string)).collect();
    }
    let mut contas = Vec::new();
    let proprio = pessoas.first().and_then(|p| p.espaco.clone());
    if let Some(espaco) = proprio.filter(|e| e != GLOBAL && estado.bancos.espacos().contains(e)) {
        let padroes = estado.bancos.com(&espaco, |con| {
            let v = crate::metodos::util::linhas(con, "SELECT * FROM recurrent_record_patterns", [])?;
            Ok(v.as_array().map(|a| a.iter().map(Padrao::da_linha).collect::<Vec<_>>()).unwrap_or_default())
        })?;
        contas = vencem_hoje(&padroes, hoje);
    }
    Ok(texto(&contas, &nomes_lembretes))
}

/// Manda o aviso de [hoje] a cada usuário com tópico em [destinos]; quantos saíram.
pub async fn enviar(estado: &Estado, destinos: &HashMap<String, String>, hoje: NaiveDate) -> Result<usize, String> {
    let usuarios = estado.acesso.usuarios();
    let mut nomes: Vec<&String> = usuarios.keys().collect();
    nomes.sort();
    let mut saiu = 0;
    for usuario in nomes {
        let Some(url) = destinos.get(usuario) else { continue };
        let Some(texto) = do_dia(estado, &usuarios, usuario, hoje).map_err(|e| e.to_string())? else { continue };
        let r = estado
            .cliente
            .post(url)
            .header("Title", "Hoje")
            .header("Tags", "spiral_calendar")
            .body(texto)
            .send()
            .await
            .and_then(|r| r.error_for_status());
        match r {
            Ok(_) => saiu += 1,
            Err(e) => tracing::warn!("Aviso do dia de {usuario} não saiu: {}", e.without_url()),
        }
    }
    Ok(saiu)
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::familia::lembretes::Lembrete;
    use chrono::TimeZone;

    fn s(v: &[&str]) -> Vec<String> {
        v.iter().map(|x| x.to_string()).collect()
    }

    #[test]
    fn sem_nada_sem_aviso() {
        assert_eq!(texto(&[], &[]), None);
    }

    #[test]
    fn so_os_nomes() {
        assert_eq!(texto(&s(&["Luz", "Internet", "Água"]), &s(&["Dentista"])).as_deref(), Some("Vence hoje: Luz, Internet e Água\nLembrete: Dentista"));
        assert_eq!(texto(&[], &s(&["A", "B"])).as_deref(), Some("Lembretes: A e B"));
        assert_eq!(texto(&s(&["Luz"]), &[]).as_deref(), Some("Vence hoje: Luz"));
    }

    fn lembrete(dono: &str, titulo: &str, compartilhado: bool, dia: NaiveDate) -> Lembrete {
        let d = dia.format("%Y-%m-%d").to_string();
        Lembrete { id: titulo.into(), dono: dono.into(), titulo: titulo.into(), inicio: d.clone(), dia: d, repetir: "nunca".into(), compartilhado }
    }

    /// Um ntfy falso: guarda (tópico, título, texto) de cada aviso.
    async fn ntfy_falso() -> (String, std::sync::Arc<std::sync::Mutex<Vec<(String, String, String)>>>) {
        let recebidos = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let r = recebidos.clone();
        let app = axum::Router::new().route(
            "/{topico}",
            axum::routing::post(move |axum::extract::Path(topico): axum::extract::Path<String>, cab: axum::http::HeaderMap, corpo: String| {
                let r = r.clone();
                async move {
                    let titulo = cab.get("Title").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
                    r.lock().unwrap().push((topico, titulo, corpo));
                    "{}"
                }
            }),
        );
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", ouvinte.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(ouvinte, app).await.unwrap() });
        (base, recebidos)
    }

    #[tokio::test]
    async fn cada_um_recebe_o_seu_no_proprio_topico() {
        let dir = tempfile::tempdir().unwrap();
        for e in ["a", "casa"] {
            crate::bancos::teste::banco_vazio(dir.path(), e);
        }
        // ana tem o espaço "a" e divide "casa" com bia: os lembretes moram em "casa".
        let usuarios = serde_json::json!({"ana": {"auth": "x", "scopes": ["a", "casa"]}, "bia": {"auth": "x", "scopes": ["casa"]}});
        std::fs::write(dir.path().join("usuarios.json"), usuarios.to_string()).unwrap();
        let estado = crate::Estado::abrir(dir.path()).unwrap();
        let hoje = NaiveDate::from_ymd_opt(2027, 3, 10).unwrap();
        let amanha = hoje.succ_opt().unwrap();
        estado
            .bancos
            .com("casa", |con| {
                crate::familia::gravar(
                    con,
                    crate::familia::lembretes::CHAVE,
                    &vec![
                        lembrete("ana", "Dentista", false, hoje),
                        lembrete("bia", "Mercado", true, hoje),
                        lembrete("bia", "Unha", false, hoje),
                        lembrete("ana", "Amanhã", true, amanha),
                    ],
                )
            })
            .unwrap();
        // A conta de luz de ana vence hoje (mensal, começou hoje).
        let inicio = chrono_tz::America::Sao_Paulo.from_local_datetime(&hoje.and_hms_opt(12, 0, 0).unwrap()).unwrap().timestamp_millis();
        estado
            .bancos
            .com("a", |con| {
                con.execute(
                    "INSERT INTO recurrent_record_patterns (id, datetime, timezone, value, title, recurrent_period, tags) VALUES ('p', ?1, 'America/Sao_Paulo', -50, 'Luz', 2, 'Boleto')",
                    [inicio],
                )?;
                Ok(())
            })
            .unwrap();
        let (base, recebidos) = ntfy_falso().await;
        let destinos: HashMap<String, String> = [("ana", format!("{base}/topico-ana")), ("bia", format!("{base}/topico-bia"))].map(|(u, t)| (u.into(), t)).into();
        assert_eq!(enviar(&estado, &destinos, hoje).await.unwrap(), 2);
        let mut r = recebidos.lock().unwrap().clone();
        r.sort();
        assert_eq!(
            r,
            [
                ("topico-ana".into(), "Hoje".into(), "Vence hoje: Luz\nLembretes: Dentista e Mercado".into()),
                ("topico-bia".into(), "Hoje".into(), "Lembretes: Mercado e Unha".into()),
            ]
        );
    }

    #[tokio::test]
    async fn sem_topico_ninguem_recebe() {
        let dir = tempfile::tempdir().unwrap();
        crate::bancos::teste::banco_vazio(dir.path(), "casa");
        std::fs::write(dir.path().join("usuarios.json"), serde_json::json!({"ana": {"auth": "x", "scopes": ["casa"]}}).to_string()).unwrap();
        let estado = crate::Estado::abrir(dir.path()).unwrap();
        let hoje = NaiveDate::from_ymd_opt(2027, 3, 10).unwrap();
        estado.bancos.com("casa", |con| crate::familia::gravar(con, crate::familia::lembretes::CHAVE, &vec![lembrete("ana", "Dentista", false, hoje)])).unwrap();
        assert_eq!(enviar(&estado, &HashMap::new(), hoje).await.unwrap(), 0);
    }
}
