mod acesso;
mod bancos;
mod config;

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
}

pub fn rotas(estado: Arc<Estado>) -> Router {
    Router::new().route("/v1/health", get(|| async { "ok" })).route("/v1/login", post(login)).with_state(estado)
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

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .init();
    let config = config::Config::do_ambiente();
    let bancos = bancos::Bancos::abrir(&config.dados)?;
    tracing::info!("Espaços: {:?}", bancos.espacos());
    let acesso = acesso::Acesso::abrir(&config.dados)?;
    let estado = Arc::new(Estado { bancos, acesso });
    let ouvinte = tokio::net::TcpListener::bind(("127.0.0.1", config.porta)).await?;
    tracing::info!("Ouvindo em 127.0.0.1:{}", config.porta);
    axum::serve(ouvinte, rotas(estado).into_make_service_with_connect_info::<SocketAddr>()).await?;
    Ok(())
}
