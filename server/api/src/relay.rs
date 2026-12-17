//! O relay das APIs públicas pelo IP deste PC (`/v1/ext/<host>/<caminho>`), como o do Worker (`server/sync`): só a
//! lista fixa de hosts, a chave da brapi e o contato da SEC postos aqui (`segredos/brapi.txt`, `sec.txt`), nunca no
//! app. Pelo IP deste PC o Banco Central e a CoinGecko não bloqueiam como bloqueiam a Cloudflare.

use std::sync::Arc;

use axum::body::Bytes;
use axum::extract::{Path, RawQuery, State};
use axum::http::{HeaderMap, Method, StatusCode, header};
use axum::response::{IntoResponse, Response};

use crate::Estado;

/// Os mesmos do Worker (`RELAY_HOSTS`) e do app (`RelayClient.hosts`).
pub const HOSTS: &[&str] = &[
    "brapi.dev",
    "query1.finance.yahoo.com",
    "query2.finance.yahoo.com",
    "api.coingecko.com",
    "api.kraken.com",
    "mempool.space",
    "api.bcb.gov.br",
    "olinda.bcb.gov.br",
    "dados.cvm.gov.br",
    "www.rad.cvm.gov.br",
    "www.sec.gov",
    "data.sec.gov",
    "api.openfigi.com",
];

/// O que o relay põe no pedido, e para onde ele vai (`base` troca o `https://<host>` nos testes).
#[derive(Default, Clone)]
pub struct Relay {
    pub brapi: Option<String>,
    pub sec: Option<String>,
    pub base: Option<String>,
}

impl Relay {
    pub fn dos_segredos() -> Relay {
        Relay {
            brapi: crate::segredos::ler("brapi.txt"),
            sec: crate::segredos::ler("sec.txt"),
            base: None,
        }
    }

    /// Repassa o pedido a [host]; um host fora da lista, ou um método além de GET e POST, é 404.
    pub async fn pedir(
        &self, cliente: &reqwest::Client, metodo: Method, host: &str, caminho: &str, busca: Option<&str>, cabecalhos: &HeaderMap, corpo: Bytes,
    ) -> Response {
        if !HOSTS.contains(&host) || !(metodo == Method::GET || metodo == Method::POST) || caminho.contains("..") {
            return (StatusCode::NOT_FOUND, "not found").into_response();
        }
        let raiz = self.base.clone().unwrap_or_else(|| format!("https://{host}"));
        let alvo = format!("{}/{caminho}{}", raiz.trim_end_matches('/'), busca.map(|b| format!("?{b}")).unwrap_or_default());
        let mut pedido = cliente.request(metodo.clone(), &alvo).header(header::USER_AGENT, "AUPP");
        for nome in [header::ACCEPT, header::CONTENT_TYPE] {
            if let Some(v) = cabecalhos.get(&nome) {
                pedido = pedido.header(nome, v);
            }
        }
        if host == "brapi.dev"
            && let Some(chave) = &self.brapi
        {
            pedido = pedido.bearer_auth(chave);
        }
        if host.ends_with("sec.gov")
            && let Some(contato) = &self.sec
        {
            pedido = pedido.header(header::USER_AGENT, contato);
        }
        if metodo == Method::POST {
            pedido = pedido.body(corpo);
        }
        let resposta = match pedido.send().await {
            Ok(r) => r,
            Err(e) => {
                tracing::warn!("Relay para {host}: {e}");
                return (StatusCode::BAD_GATEWAY, "upstream").into_response();
            }
        };
        let status = StatusCode::from_u16(resposta.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
        let mut saida = HeaderMap::new();
        for nome in [header::CONTENT_TYPE, header::LAST_MODIFIED, header::RETRY_AFTER] {
            if let Some(v) = resposta.headers().get(nome.as_str()).and_then(|v| v.to_str().ok()).and_then(|v| v.parse().ok()) {
                saida.insert(nome, v);
            }
        }
        let corpo = resposta.bytes().await.unwrap_or_default();
        (status, saida, corpo).into_response()
    }
}

/// `/v1/ext/{*resto}`: só com uma sessão válida (`Authorization: Bearer <token>`).
pub async fn rota(
    State(estado): State<Arc<Estado>>, Path(resto): Path<String>, RawQuery(busca): RawQuery, metodo: Method, cabecalhos: HeaderMap, corpo: Bytes,
) -> Response {
    let token = cabecalhos.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("Bearer "));
    if token.and_then(|t| estado.acesso.sessao(t)).is_none() {
        return (StatusCode::UNAUTHORIZED, "unauthorized").into_response();
    }
    let (host, caminho) = resto.split_once('/').unwrap_or((resto.as_str(), ""));
    Relay::dos_segredos().pedir(&estado.cliente, metodo, host, caminho, busca.as_deref(), &cabecalhos, corpo).await
}

#[cfg(test)]
mod testes {
    use super::*;
    use axum::routing::any;

    #[tokio::test]
    async fn relay_so_hosts_conhecidos() {
        let cliente = reqwest::Client::new();
        let r = Relay::default();
        for (metodo, host) in [(Method::GET, "exemplo.com"), (Method::DELETE, "brapi.dev"), (Method::GET, "brapi.dev.exemplo.com")] {
            let resposta = r.pedir(&cliente, metodo, host, "api/quote", None, &HeaderMap::new(), Bytes::new()).await;
            assert_eq!(resposta.status(), StatusCode::NOT_FOUND, "{host}");
        }
    }

    #[tokio::test]
    async fn relay_poe_a_chave_da_brapi() {
        // A brapi falsa devolve o que recebeu.
        let app = axum::Router::new().route(
            "/{*resto}",
            any(|Path(resto): Path<String>, RawQuery(q): RawQuery, h: HeaderMap| async move {
                let auth = h.get(header::AUTHORIZATION).map(|v| v.to_str().unwrap().to_string()).unwrap_or_default();
                ([(header::CONTENT_TYPE, "application/json")], format!("{resto}?{}|{auth}", q.unwrap_or_default()))
            }),
        );
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let porta = ouvinte.local_addr().unwrap().port();
        tokio::spawn(async move { axum::serve(ouvinte, app).await.unwrap() });
        let r = Relay {
            brapi: Some("chave-inventada".into()),
            sec: None,
            base: Some(format!("http://127.0.0.1:{porta}")),
        };
        let mut cabecalhos = HeaderMap::new();
        // A chave do app, se viesse, não passa: vai a do servidor.
        cabecalhos.insert(header::AUTHORIZATION, "Bearer do-app".parse().unwrap());
        let resposta = r
            .pedir(&reqwest::Client::new(), Method::GET, "brapi.dev", "api/quote/PETR4", Some("range=1d"), &cabecalhos, Bytes::new())
            .await;
        assert_eq!(resposta.status(), StatusCode::OK);
        assert_eq!(resposta.headers()[header::CONTENT_TYPE], "application/json");
        let corpo = axum::body::to_bytes(resposta.into_body(), 1 << 20).await.unwrap();
        assert_eq!(&corpo[..], b"api/quote/PETR4?range=1d|Bearer chave-inventada");
    }
}
