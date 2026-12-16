//! O que vem do ambiente: a pasta dos dados e a porta.

use std::path::PathBuf;

pub struct Config {
    pub dados: PathBuf,
    pub porta: u16,
}

impl Config {
    pub fn do_ambiente() -> Config {
        let dados = std::env::var_os("AUPP_DADOS")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").expect("HOME")).join(".local/share/aupp-casa"));
        let porta = std::env::var("AUPP_PORTA").ok().map(|p| p.parse().expect("AUPP_PORTA: número")).unwrap_or(7450);
        Config { dados, porta }
    }
}
