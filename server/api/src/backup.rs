//! O backup diário de cada espaço no R2, cifrado: o banco (`VACUUM INTO`) selado no formato dos backups do app
//! (`SealedSnapshot` em `lib/hybrid_sync/hybrid-sync-core.dart`: AES-256-GCM com a chave derivada da chave do
//! espaço, o cabeçalho como dado associado), enviado pelo Worker como `aupp_backup_<dia>_servidor.enc`. O app abre e
//! restaura como um backup dele. Ficam os últimos 30 do servidor.

use std::io::Write;

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use chrono::{Local, NaiveDate, Utc};
use rusqlite::Connection;
use serde_json::json;
use sha2::Sha256;

use crate::bancos::{Erro, VERSAO};

/// O aparelho no nome do arquivo (`DailyBackup`).
pub const APARELHO: &str = "servidor";
/// `currentIterations` do app.
pub const VOLTAS: u32 = 600_000;
/// A versão de compatibilidade do formato (a do app quando ele foi copiado).
pub const COMPAT: i64 = 24;
pub const GUARDAR: usize = 30;

/// `DailyBackup.nameFor`.
pub fn nome(dia: NaiveDate) -> String {
    format!("aupp_backup_{}_{APARELHO}.enc", dia.format("%Y-%m-%d"))
}

/// Os backups do servidor além dos [GUARDAR] mais novos (os dos aparelhos ficam como estão).
pub fn para_apagar(nomes: &[String]) -> Vec<String> {
    let fim = format!("_{APARELHO}.enc");
    let mut meus: Vec<&String> = nomes.iter().filter(|n| n.starts_with("aupp_backup_") && n.ends_with(&fim)).collect();
    // O dia vem logo depois do prefixo: a ordem do nome é a dos dias.
    meus.sort_by(|a, b| b.cmp(a));
    meus.into_iter().skip(GUARDAR).cloned().collect()
}

/// `packDatabase`: o tamanho das preferências (4 bytes), elas, e o banco.
pub fn pacote(preferencias: &str, banco: &[u8]) -> Vec<u8> {
    let mut v = Vec::with_capacity(4 + preferencias.len() + banco.len());
    v.extend_from_slice(&(preferencias.len() as u32).to_be_bytes());
    v.extend_from_slice(preferencias.as_bytes());
    v.extend_from_slice(banco);
    v
}

fn aleatorio<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    getrandom::fill(&mut b).expect("getrandom");
    b
}

/// `sealSnapshotIterated`, com a chave do espaço como senha.
pub fn selar(plano: &[u8], chave_do_espaco: &str, em: chrono::DateTime<Utc>) -> String {
    let sal: [u8; 16] = aleatorio();
    let mut chave = [0u8; 32];
    pbkdf2::pbkdf2_hmac::<Sha256>(chave_do_espaco.as_bytes(), &sal, VOLTAS, &mut chave);
    let cabecalho = json!({"rev": "backup", "chain": [], "device": APARELHO, "at": em.format("%Y-%m-%dT%H:%M:%S%.6fZ").to_string(),
        "dbVersion": VERSAO, "compat": COMPAT, "appVersion": concat!("aupp-api ", env!("CARGO_PKG_VERSION")), "payload": "sqlite"})
    .to_string();
    let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    gz.write_all(plano).expect("gzip na memória");
    let comprimido = gz.finish().expect("gzip na memória");
    let nonce: [u8; 12] = aleatorio();
    let cifra = Aes256Gcm::new_from_slice(&chave).expect("chave de 32 bytes");
    let selado = cifra.encrypt(&Nonce::from(nonce), Payload { msg: &comprimido, aad: cabecalho.as_bytes() }).expect("AES-GCM na memória");
    json!({"format": "aupp-sync-1", "header": cabecalho, "salt": STANDARD.encode(sal), "iter": VOLTAS, "nonce": STANDARD.encode(nonce),
        "data": STANDARD.encode(selado)})
    .to_string()
}

/// O banco inteiro, consistente, como um arquivo (`VACUUM INTO` numa pasta temporária).
pub fn copia(con: &Connection) -> Result<Vec<u8>, Erro> {
    let pasta = tempfile::tempdir().map_err(|e| Erro::Argumento(e.to_string()))?;
    let destino = pasta.path().join("copia.db");
    con.execute("VACUUM INTO ?1", [destino.to_string_lossy()])?;
    std::fs::read(&destino).map_err(|e| Erro::Argumento(e.to_string()))
}

/// O arquivo do backup de [espaco], pronto para ir: nenhum sem a chave do espaço nos segredos.
pub fn arquivo(con: &Connection, espaco: &str) -> Result<Option<String>, Erro> {
    let Some(chave) = crate::segredos::ler(&format!("chaves/{espaco}.txt")) else {
        return Ok(None);
    };
    let banco = copia(con)?;
    Ok(Some(selar(&pacote("{}", &banco), &chave, Utc::now())))
}

/// Grava [texto] em [url] no Worker, que só aceita com condição: novo (`If-None-Match: *`), ou, se já existe (o do
/// dia, regravado), com o `If-Match` da versão que está lá.
pub async fn por(cliente: &reqwest::Client, url: &str, token: &str, texto: String) -> Result<(), String> {
    let enviar = |condicao: (&'static str, String)| {
        cliente
            .put(url)
            .bearer_auth(token)
            .header("Content-Type", "application/octet-stream")
            .header(condicao.0, condicao.1)
            .body(texto.clone())
            .send()
    };
    let mut r = enviar(("If-None-Match", "*".into())).await.map_err(|e| format!("Sem conexão com o R2: {e}"))?;
    if r.status() == reqwest::StatusCode::PRECONDITION_FAILED {
        let atual = cliente.get(url).bearer_auth(token).send().await.map_err(|e| format!("Sem conexão com o R2: {e}"))?;
        let etag = atual.headers().get("etag").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
        r = enviar(("If-Match", etag)).await.map_err(|e| format!("Sem conexão com o R2: {e}"))?;
    }
    if !r.status().is_success() {
        return Err(format!("O R2 respondeu {}", r.status()));
    }
    Ok(())
}

/// Envia o backup de hoje de [espaco] ao Worker e apaga os velhos. Sem os segredos (`worker.txt`, `r2.txt` e a chave
/// do espaço), não faz nada e diz por quê.
pub async fn enviar(estado: &crate::Estado, espaco: &str) -> Result<String, String> {
    let (Some(base), Some(token)) = (crate::segredos::ler("worker.txt"), crate::segredos::ler("r2.txt")) else {
        return Ok("Sem o endereço ou o token do R2".into());
    };
    let Some(texto) = estado.bancos.com(espaco, |con| arquivo(con, espaco)).map_err(|e| e.to_string())? else {
        return Ok("Sem a chave do espaço".into());
    };
    let base = format!("{}/v1/s/{espaco}/files", base.trim_end_matches('/'));
    let cliente = reqwest::Client::new();
    let nome = nome(Local::now().date_naive());
    por(&cliente, &format!("{base}/{nome}"), &token, texto).await?;
    // Os velhos: falhar aqui não desfaz o de hoje.
    if let Ok(lista) = cliente.get(&base).bearer_auth(&token).send().await
        && let Ok(v) = lista.json::<serde_json::Value>().await
    {
        let nomes: Vec<String> = v["files"].as_array().into_iter().flatten().filter_map(|f| f["name"].as_str().map(str::to_string)).collect();
        for velho in para_apagar(&nomes) {
            let _ = cliente.delete(format!("{base}/{velho}")).bearer_auth(&token).send().await;
        }
    }
    Ok(format!("{nome} enviado"))
}

#[cfg(test)]
mod testes {
    use super::*;

    /// Um Worker falso com a regra do de verdade: sem condição, 428; novo só com `If-None-Match: *`; trocar só com
    /// o `If-Match` da versão guardada.
    async fn worker_falso() -> (String, std::sync::Arc<parking_lot::Mutex<Option<(String, String)>>>) {
        use axum::http::{HeaderMap, StatusCode};
        use axum::routing::put;
        let guardado = std::sync::Arc::new(parking_lot::Mutex::new(None::<(String, String)>));
        let g = guardado.clone();
        let app = axum::Router::new().route(
            "/arquivo",
            put(move |h: HeaderMap, corpo: String| {
                let g = g.clone();
                async move {
                    let mut atual = g.lock();
                    let se = |n: &str| h.get(n).and_then(|v| v.to_str().ok()).map(str::to_string);
                    let ok = match (se("If-Match"), se("If-None-Match").as_deref(), atual.as_ref()) {
                        (None, Some("*"), None) => true,
                        (Some(m), _, Some((etag, _))) => &m == etag,
                        (None, Some("*"), Some(_)) => return (StatusCode::PRECONDITION_FAILED, HeaderMap::new()),
                        _ => return (StatusCode::PRECONDITION_REQUIRED, HeaderMap::new()),
                    };
                    if !ok {
                        return (StatusCode::PRECONDITION_FAILED, HeaderMap::new());
                    }
                    *atual = Some((format!("v{}", corpo.len()), corpo));
                    (StatusCode::OK, HeaderMap::new())
                }
            })
            .get({
                let g = guardado.clone();
                move || {
                    let g = g.clone();
                    async move {
                        match g.lock().clone() {
                            Some((etag, corpo)) => (StatusCode::OK, [("etag", etag)], corpo),
                            None => (StatusCode::NOT_FOUND, [("etag", String::new())], String::new()),
                        }
                    }
                }
            }),
        );
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let porta = ouvinte.local_addr().unwrap().port();
        tokio::spawn(async move { axum::serve(ouvinte, app).await.unwrap() });
        (format!("http://127.0.0.1:{porta}/arquivo"), guardado)
    }

    #[tokio::test]
    async fn envia_novo_e_regrava_o_do_dia() {
        let (url, guardado) = worker_falso().await;
        let cliente = reqwest::Client::new();
        por(&cliente, &url, "tok", "primeiro".into()).await.unwrap();
        por(&cliente, &url, "tok", "segundo, maior".into()).await.unwrap();
        assert_eq!(guardado.lock().as_ref().unwrap().1, "segundo, maior");
    }

    #[test]
    fn um_por_dia_e_ficam_os_ultimos_30_do_servidor() {
        let dia = NaiveDate::from_ymd_opt(2026, 12, 16).unwrap();
        assert_eq!(nome(dia), "aupp_backup_2026-12-16_servidor.enc");
        let mut nomes: Vec<String> = (0..33).map(|i| nome(dia - chrono::Duration::days(i))).collect();
        nomes.push("aupp_backup_2020-01-01_pc-servidor.enc".into());
        nomes.push("aupp_sync.enc".into());
        assert_eq!(
            para_apagar(&nomes),
            [
                nome(dia - chrono::Duration::days(30)),
                nome(dia - chrono::Duration::days(31)),
                nome(dia - chrono::Duration::days(32))
            ]
        );
    }

    #[test]
    fn selado_abre_com_a_chave_e_o_cabecalho() {
        let texto = selar(&pacote("{}", b"banco"), "CHAVE", Utc::now());
        let v: serde_json::Value = serde_json::from_str(&texto).unwrap();
        let sal = STANDARD.decode(v["salt"].as_str().unwrap()).unwrap();
        let mut chave = [0u8; 32];
        pbkdf2::pbkdf2_hmac::<Sha256>(b"CHAVE", &sal, VOLTAS, &mut chave);
        let nonce: [u8; 12] = STANDARD.decode(v["nonce"].as_str().unwrap()).unwrap().try_into().unwrap();
        let dados = STANDARD.decode(v["data"].as_str().unwrap()).unwrap();
        let cifra = Aes256Gcm::new_from_slice(&chave).unwrap();
        let aberto = cifra
            .decrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: &dados,
                    aad: v["header"].as_str().unwrap().as_bytes(),
                },
            )
            .unwrap();
        let mut plano = Vec::new();
        std::io::Read::read_to_end(&mut flate2::read::GzDecoder::new(&aberto[..]), &mut plano).unwrap();
        assert_eq!(plano, pacote("{}", b"banco"));
        // Outro cabeçalho não abre.
        assert!(cifra.decrypt(&Nonce::from(nonce), Payload { msg: &dados, aad: b"{}" }).is_err());
    }
}
