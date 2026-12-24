//! O que vem do ambiente: a pasta dos dados, o endereço e a porta.

use std::path::PathBuf;

pub struct Config {
    pub dados: PathBuf,
    /// `AUPP_ESCUTA`: 127.0.0.1 fora do contêiner (só o túnel chega); 0.0.0.0 dentro dele, onde só chega o que o Podman
    /// publica.
    pub escuta: String,
    pub porta: u16,
}

impl Config {
    pub fn do_ambiente() -> Config {
        let dados = std::env::var_os("AUPP_DADOS")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").expect("HOME")).join(".local/share/aupp-api"));
        let porta = std::env::var("AUPP_PORTA").ok().map(|p| p.parse().expect("AUPP_PORTA: número")).unwrap_or(7450);
        let escuta = std::env::var("AUPP_ESCUTA").unwrap_or_else(|_| "127.0.0.1".into());
        Config { dados, escuta, porta }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn escuta_padrao_e_local() {
        assert_eq!(super::Config::do_ambiente().escuta, "127.0.0.1");
    }
}
