mod bancos;
mod config;

use std::sync::Arc;

use axum::Router;
use axum::routing::get;

pub struct Estado {
    pub bancos: bancos::Bancos,
}

pub fn rotas(estado: Arc<Estado>) -> Router {
    Router::new().route("/v1/health", get(|| async { "ok" })).with_state(estado)
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .init();
    let config = config::Config::do_ambiente();
    let bancos = bancos::Bancos::abrir(&config.dados)?;
    tracing::info!("Espaços: {:?}", bancos.espacos());
    let estado = Arc::new(Estado { bancos });
    let ouvinte = tokio::net::TcpListener::bind(("127.0.0.1", config.porta)).await?;
    tracing::info!("Ouvindo em 127.0.0.1:{}", config.porta);
    axum::serve(ouvinte, rotas(estado)).await?;
    Ok(())
}
