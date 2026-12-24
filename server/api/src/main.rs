use std::sync::Arc;

use aupp_api::{Estado, config, servir};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .init();
    // `aupp-api --hash-senha < senha`: o `auth` de um usuário de `usuarios.json` (Argon2id), sem abrir nada.
    if std::env::args().any(|a| a == "--hash-senha") {
        let mut senha = String::new();
        std::io::stdin().read_line(&mut senha)?;
        let senha = senha.trim_end_matches(['\n', '\r']);
        anyhow::ensure!(senha.chars().count() >= 12, "Senha curta demais (mínimo 12)");
        println!("{}", aupp_api::acesso::hash_da_senha(senha));
        return Ok(());
    }
    let config = config::Config::do_ambiente();
    let estado = Arc::new(Estado::abrir(&config.dados)?);
    // `aupp-api selar <espaço> <arquivo>`: o backup do espaço, selado como o do R2, num arquivo.
    let args: Vec<String> = std::env::args().collect();
    if let [_, comando, espaco, saida] = &args[..]
        && comando == "selar"
    {
        let texto = estado
            .bancos
            .com(espaco, |con| aupp_api::backup::arquivo(con, espaco))
            .map_err(|e| anyhow::anyhow!("{e}"))?
            .ok_or_else(|| anyhow::anyhow!("Sem a chave de {espaco}"))?;
        std::fs::write(saida, texto)?;
        return Ok(());
    }
    tracing::info!("Espaços: {:?}", estado.bancos.espacos());
    let ouvinte = tokio::net::TcpListener::bind((config.escuta.as_str(), config.porta)).await?;
    tracing::info!("Ouvindo em {}:{}", config.escuta, config.porta);
    aupp_api::trabalhos::iniciar(estado.clone());
    servir(ouvinte, estado).await?;
    Ok(())
}
