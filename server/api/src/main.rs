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
    // `aupp-api --bandeja`: só o ícone, à parte do servidor do serviço aupp-api; não abre os bancos.
    if std::env::args().any(|a| a == "--bandeja") {
        bandeja::rodar(config.dados.clone(), config.porta);
    }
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
    let ouvinte = tokio::net::TcpListener::bind(("127.0.0.1", config.porta)).await?;
    tracing::info!("Ouvindo em 127.0.0.1:{}", config.porta);
    aupp_api::trabalhos::iniciar(estado.clone());
    servir(ouvinte, estado).await?;
    Ok(())
}

/// O ícone do AUPP na bandeja, com o nome e a porta no topo do menu. Parar e reiniciar mexem no serviço `aupp-api`
/// (que leva o ícone junto: PartOf no aupp-api-bandeja.service).
mod bandeja {
    use tao::event::{Event, StartCause};
    use tao::event_loop::{ControlFlow, EventLoopBuilder};
    use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
    use tray_icon::{Icon, TrayIconBuilder};

    const PARAR: &str = "Parar o servidor";

    fn servico(acao: &str) {
        match std::process::Command::new("systemctl").args(["--user", acao, "aupp-api"]).status() {
            Ok(s) if s.success() => {}
            r => tracing::error!("[BANDEJA] systemctl --user {acao} aupp-api: {r:?}"),
        }
    }

    pub fn rodar(dados: std::path::PathBuf, porta: u16) -> ! {
        let event_loop = EventLoopBuilder::<MenuEvent>::with_user_event().build();
        let proxy = event_loop.create_proxy();
        MenuEvent::set_event_handler(Some(std::sync::Arc::new(move |e| {
            let _ = proxy.send_event(e);
        })));
        let titulo = MenuItem::new(format!("AUPP API {}", env!("CARGO_PKG_VERSION")), false, None);
        let endereco = MenuItem::new(format!("127.0.0.1:{porta}"), false, None);
        let pasta = MenuItem::new("Abrir a pasta dos bancos", true, None);
        let reiniciar = MenuItem::new("Reiniciar o servidor", true, None);
        let parar = MenuItem::new(PARAR, true, None);
        let mut tray = None;
        // Parar pede um segundo clique em até 15 s: sem servidor, nenhum aparelho abre os dados.
        let mut confirmar_ate: Option<std::time::Instant> = None;
        event_loop.run(move |event, _, flow| {
            *flow = ControlFlow::Wait;
            if confirmar_ate.is_some_and(|t| std::time::Instant::now() >= t) {
                confirmar_ate = None;
                parar.set_text(PARAR)
            }
            if let Some(t) = confirmar_ate {
                *flow = ControlFlow::WaitUntil(t)
            }
            match event {
                Event::NewEvents(StartCause::Init) => {
                    let menu = Menu::with_items(&[
                        &titulo,
                        &endereco,
                        &PredefinedMenuItem::separator(),
                        &pasta,
                        &reiniciar,
                        &PredefinedMenuItem::separator(),
                        &parar,
                    ])
                    .expect("menu da bandeja");
                    tray = Some(
                        TrayIconBuilder::new()
                            .with_menu(Box::new(menu))
                            .with_menu_on_left_click(true)
                            .with_tooltip("AUPP API")
                            .with_icon(icone())
                            .build()
                            .expect("ícone da bandeja"),
                    );
                }
                Event::UserEvent(e) if e.id == *pasta.id() => {
                    if let Err(e) = open::that(dados.join("bancos")) {
                        tracing::warn!("[BANDEJA] abrir a pasta: {e}")
                    }
                }
                Event::UserEvent(e) if e.id == *reiniciar.id() => servico("restart"),
                Event::UserEvent(e) if e.id == *parar.id() && confirmar_ate.is_none() => {
                    let t = std::time::Instant::now() + std::time::Duration::from_secs(15);
                    confirmar_ate = Some(t);
                    parar.set_text("Clique de novo para parar: os aparelhos ficam sem dados");
                    *flow = ControlFlow::WaitUntil(t);
                }
                Event::UserEvent(e) if e.id == *parar.id() => {
                    tracing::info!("[BANDEJA] servidor parado pela bandeja");
                    servico("stop");
                    tray.take();
                    std::process::exit(0)
                }
                _ => {}
            }
        })
    }

    /// O ícone do app (o mesmo do lançador), lido do PNG embutido.
    fn icone() -> Icon {
        let png = include_bytes!("../../../linux/assets/aupp.png");
        let mut leitor = png::Decoder::new(std::io::Cursor::new(&png[..]));
        leitor.set_transformations(png::Transformations::EXPAND | png::Transformations::ALPHA | png::Transformations::STRIP_16);
        let mut leitor = leitor.read_info().expect("ícone do AUPP");
        let mut px = vec![0; leitor.output_buffer_size().expect("tamanho do ícone")];
        let info = leitor.next_frame(&mut px).expect("ícone do AUPP");
        px.truncate(info.buffer_size());
        // Cinza vira RGBA também: o PNG pode vir com menos canais.
        let rgba: Vec<u8> = match info.color_type {
            png::ColorType::Rgba => px,
            png::ColorType::GrayscaleAlpha => px.chunks(2).flat_map(|c| [c[0], c[0], c[0], c[1]]).collect(),
            outro => panic!("ícone do AUPP em {outro:?}"),
        };
        Icon::from_rgba(rgba, info.width, info.height).expect("ícone da bandeja")
    }
}
