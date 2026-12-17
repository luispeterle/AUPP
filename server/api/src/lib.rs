//! AUPP API: dono do banco; os aparelhos só pedem.

pub mod acesso;
pub mod backup;
pub mod bancos;
pub mod config;
pub mod dinzo;
pub mod familia;
pub mod global;
pub mod historico;
pub mod metodos;
pub mod padroes;
pub mod pendencias;
pub mod recorrentes_gerar;
pub mod relay;
pub mod segredos;
pub mod trabalhos;
pub mod ws;

use std::sync::Arc;

use std::net::SocketAddr;

use axum::extract::{ConnectInfo, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};

pub struct Estado {
    pub bancos: bancos::Bancos,
    pub acesso: acesso::Acesso,
    pub avisos: ws::Avisos,
    pub trabalhos: trabalhos::Trabalhos,
    /// O cliente HTTP do relay (as conexões ficam abertas entre pedidos).
    pub cliente: reqwest::Client,
}

impl Estado {
    pub fn abrir(dados: &std::path::Path) -> anyhow::Result<Estado> {
        let acesso = acesso::Acesso::abrir(dados)?;
        global::preparar(dados, &acesso.usuarios())?;
        let bancos = bancos::Bancos::abrir(dados)?;
        global::mover(&bancos).map_err(|e| anyhow::anyhow!("{e}"))?;
        padroes::garantir_todos(&bancos).map_err(|e| anyhow::anyhow!("{e}"))?;
        let avisos = ws::Avisos::para(&bancos.espacos());
        Ok(Estado {
            bancos,
            acesso,
            avisos,
            trabalhos: trabalhos::Trabalhos::abrir(dados)?,
            cliente: reqwest::Client::new(),
        })
    }
}

/// Atende em [ouvinte] até o processo acabar.
pub async fn servir(ouvinte: tokio::net::TcpListener, estado: Arc<Estado>) -> std::io::Result<()> {
    axum::serve(ouvinte, rotas(estado).into_make_service_with_connect_info::<SocketAddr>()).await
}

pub fn rotas(estado: Arc<Estado>) -> Router {
    Router::new()
        .route("/v1/health", get(|| async { "ok" }))
        .route("/v1/login", post(login))
        .route("/v1/ws", get(ws::conectar))
        .route("/v1/ext/{*resto}", axum::routing::any(relay::rota))
        .with_state(estado)
        // O app web vem de outro endereço. Qualquer origem: a sessão vai num cabeçalho, nunca em cookie.
        .layer(
            tower_http::cors::CorsLayer::new()
                .allow_origin(tower_http::cors::Any)
                .allow_methods([axum::http::Method::GET, axum::http::Method::POST])
                .allow_headers([axum::http::header::CONTENT_TYPE, axum::http::header::AUTHORIZATION]),
        )
}

/// O IP de quem pede: o que a Cloudflare diz, ou o do socket (direto, sem túnel).
fn ip_de(cabecalhos: &HeaderMap, socket: SocketAddr) -> String {
    cabecalhos
        .get("CF-Connecting-IP")
        .and_then(|v| v.to_str().ok())
        .map(str::to_string)
        .unwrap_or_else(|| socket.ip().to_string())
}

async fn login(
    State(estado): State<Arc<Estado>>, ConnectInfo(socket): ConnectInfo<SocketAddr>, cabecalhos: HeaderMap, Json(pedido): Json<acesso::PedidoLogin>,
) -> Response {
    let ip = ip_de(&cabecalhos, socket);
    let estado2 = estado.clone();
    let r = tokio::task::spawn_blocking(move || estado2.acesso.login(&pedido, &ip)).await.expect("login");
    match r {
        Ok(resposta) => Json(resposta).into_response(),
        Err(acesso::FalhaLogin::Negado) => (StatusCode::UNAUTHORIZED, Json(serde_json::json!({"error": "denied"}))).into_response(),
        Err(acesso::FalhaLogin::Devagar) => (StatusCode::TOO_MANY_REQUESTS, Json(serde_json::json!({"error": "slow down"}))).into_response(),
    }
}
