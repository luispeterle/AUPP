//! Quantos pedidos à Dinzo (`dinzo-rate-limit.dart`): 80 por minuto deste lado (a Dinzo aceita 120) e o total de
//! 24 h, que a Dinzo limita a 5.000 por dia.

use std::collections::BTreeMap;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use parking_lot::Mutex;

/// Deste lado, por minuto (a Dinzo aceita 120).
pub const POR_MINUTO: usize = 80;
const JANELA_MS: i64 = 60_000;
/// O que o servidor se permite sozinho num dia (a Dinzo limita a 5.000).
pub const POR_DIA: i64 = 4000;

fn agora_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis() as i64
}

/// Quanto esperar para mandar mais um sem passar de [limite] no último minuto (`waitFor`).
pub fn espera(enviados: &[i64], agora: i64, limite: usize) -> Duration {
    let mut recentes: Vec<i64> = enviados.iter().copied().filter(|t| agora - t < JANELA_MS).collect();
    recentes.sort();
    if recentes.len() < limite {
        return Duration::ZERO;
    }
    let livre = recentes[recentes.len() - limite] + JANELA_MS;
    Duration::from_millis((livre - agora).max(0) as u64)
}

#[derive(Default)]
struct Estado {
    enviados: Vec<i64>,
    /// Minuto → pedidos, das últimas 24 h.
    por_minuto: BTreeMap<i64, i64>,
    restante: Option<i64>,
    bloqueado_ate: Option<i64>,
}

/// O limitador do servidor: um por processo, compartilhado por todas as sincronizações.
#[derive(Default)]
pub struct Limitador {
    estado: Mutex<Estado>,
    vez: tokio::sync::Mutex<()>,
}

impl Limitador {
    /// Espera a vez e conta o pedido (`acquire`).
    pub async fn pegar(&self) {
        let _vez = self.vez.lock().await;
        let pausa = espera(&self.estado.lock().enviados, agora_ms(), POR_MINUTO);
        if !pausa.is_zero() {
            tokio::time::sleep(pausa).await;
        }
        let agora = agora_ms();
        let mut e = self.estado.lock();
        e.enviados.retain(|t| agora - t < JANELA_MS);
        e.enviados.push(agora);
        let minuto = agora / 60_000;
        e.por_minuto.retain(|m, _| minuto - m < 1440);
        *e.por_minuto.entry(minuto).or_default() += 1;
    }

    pub fn ultimo_minuto(&self) -> usize {
        let agora = agora_ms();
        self.estado.lock().enviados.iter().filter(|t| agora - **t < JANELA_MS).count()
    }

    pub fn ultimas_24h(&self) -> i64 {
        let minuto = agora_ms() / 60_000;
        self.estado.lock().por_minuto.iter().filter(|(m, _)| minuto - **m < 1440).map(|(_, n)| n).sum()
    }

    /// O cabeçalho `RateLimit` da resposta (`r=` é quanto resta no minuto da Dinzo).
    pub fn anotar_servidor(&self, cabecalho: Option<&str>) {
        let Some(c) = cabecalho else { return };
        let Some(i) = c.find("r=") else { return };
        let n: String = c[i + 2..].chars().take_while(char::is_ascii_digit).collect();
        if let Ok(n) = n.parse() {
            self.estado.lock().restante = Some(n);
        }
    }

    pub fn restante_no_servidor(&self) -> Option<i64> {
        self.estado.lock().restante
    }

    /// A cota do dia acabou: nada até [segundos] passarem (`block`).
    pub fn bloquear(&self, segundos: i64) {
        self.estado.lock().bloqueado_ate = Some(agora_ms() + segundos * 1000);
    }

    /// Até quando (ms) a Dinzo recusa, se recusa agora.
    pub fn bloqueado_ate(&self) -> Option<i64> {
        self.estado.lock().bloqueado_ate.filter(|t| *t > agora_ms())
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    const AGORA: i64 = 1_000_000;

    #[test]
    fn under_the_budget_nothing_waits() {
        let enviados: Vec<i64> = (0..79).map(|i| AGORA - i * 100).collect();
        assert_eq!(espera(&enviados, AGORA, POR_MINUTO), Duration::ZERO);
    }

    #[test]
    fn at_80_in_the_last_minute_waits_until_the_oldest_leaves_it() {
        let mut enviados = vec![AGORA - 50_000];
        enviados.extend((0..79).map(|i| AGORA - i * 10));
        assert_eq!(espera(&enviados, AGORA, POR_MINUTO), Duration::from_secs(10));
    }

    #[test]
    fn requests_older_than_a_minute_do_not_count() {
        let enviados: Vec<i64> = (0..200).map(|i| AGORA - 61_000 - i).collect();
        assert_eq!(espera(&enviados, AGORA, POR_MINUTO), Duration::ZERO);
    }

    #[tokio::test]
    async fn counts_the_last_minute_and_the_last_24_h() {
        let l = Limitador::default();
        for _ in 0..3 {
            l.pegar().await;
        }
        assert_eq!((l.ultimo_minuto(), l.ultimas_24h()), (3, 3));
        l.anotar_servidor(Some("\"default\";r=117;t=60"));
        assert_eq!(l.restante_no_servidor(), Some(117));
    }
}
