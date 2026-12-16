use std::sync::Arc;

use aupp_casa::{Estado, config, servir};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .init();
    let config = config::Config::do_ambiente();
    let estado = Arc::new(Estado::abrir(&config.dados)?);
    // `aupp-casa selar <espaço> <arquivo>`: o backup do espaço, selado como o do R2, num arquivo.
    let args: Vec<String> = std::env::args().collect();
    if let [_, comando, espaco, saida] = &args[..]
        && comando == "selar"
    {
        let texto = estado
            .bancos
            .com(espaco, |con| aupp_casa::backup::arquivo(con, espaco))
            .map_err(|e| anyhow::anyhow!("{e}"))?
            .ok_or_else(|| anyhow::anyhow!("Sem a chave de {espaco}"))?;
        std::fs::write(saida, texto)?;
        return Ok(());
    }
    tracing::info!("Espaços: {:?}", estado.bancos.espacos());
    let ouvinte = tokio::net::TcpListener::bind(("127.0.0.1", config.porta)).await?;
    tracing::info!("Ouvindo em 127.0.0.1:{}", config.porta);
    aupp_casa::trabalhos::iniciar(estado.clone());
    servir(ouvinte, estado).await?;
    Ok(())
}
