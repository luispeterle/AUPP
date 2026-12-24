//! `GET /v1/status`: de dentro da Cloudflare, se cada serviço do PC responde (os endereços no segredo `ALVOS`,
//! `{"nome": "url"}`, fora do git) e, quando não, em que ponto parou. Pelo status que a Cloudflare devolve: 502 ou
//! 504, o túnel chegou ao PC mas o serviço não respondeu; 530, o túnel não está ligado (o PC desligado, sem
//! internet ou o contêiner do túnel parado). Todos sem túnel: o PC. Só quando o app pede (o botão de status).

use std::collections::BTreeMap;

use futures_util::future::{Either, join_all, select};
use serde_json::{Value, json};
use worker::{AbortController, Delay, Env, Fetch, Response, Result, Url};

const ESPERA_MS: u64 = 8_000;

/// Onde parou: `no_ar`, `servico_fora`, `tunel_fora`, `erro` ou `sem_resposta`.
pub fn situacao(status: Option<u16>) -> &'static str {
    match status {
        Some(s) if s < 500 => "no_ar",
        Some(502 | 504) => "servico_fora",
        Some(530) => "tunel_fora",
        Some(_) => "erro",
        None => "sem_resposta",
    }
}

fn texto(situacao: &str) -> &'static str {
    match situacao {
        "no_ar" => "No ar",
        "servico_fora" => "Serviço parado no PC",
        "tunel_fora" => "Túnel parado",
        "erro" => "Erro no serviço",
        _ => "Não respondeu",
    }
}

fn lista(nomes: &[&str]) -> String {
    match nomes {
        [] => String::new(),
        [um] => um.to_string(),
        [resto @ .., ultimo] => format!("{} e {ultimo}", resto.join(", ")),
    }
}

/// O que o app mostra, de (nome, status) de cada alvo.
pub fn relatorio(alvos: &[(String, Option<u16>)]) -> Value {
    let fora: Vec<&str> = alvos.iter().filter(|(_, s)| situacao(*s) != "no_ar").map(|(n, _)| n.as_str()).collect();
    let sem_tunel = alvos.iter().all(|(_, s)| matches!(situacao(*s), "tunel_fora" | "sem_resposta"));
    let resumo = if fora.is_empty() {
        "Tudo no ar".to_string()
    } else if alvos.len() > 1 && sem_tunel {
        "PC desligado ou sem internet".to_string()
    } else {
        format!("Fora: {}", lista(&fora))
    };
    let itens: Vec<Value> = alvos
        .iter()
        .map(|(nome, s)| {
            let sit = situacao(*s);
            json!({"nome": nome, "ok": sit == "no_ar", "situacao": sit, "texto": texto(sit), "status": s})
        })
        .collect();
    json!({"resumo": resumo, "alvos": itens})
}

async fn status_de(url: &str) -> Option<u16> {
    let url = Url::parse(url).ok()?;
    let parar = AbortController::default();
    let (fetch, sinal) = (Fetch::Url(url), parar.signal());
    let pedido = fetch.send_with_signal(&sinal);
    let espera = Delay::from(std::time::Duration::from_millis(ESPERA_MS));
    // Num `let`: o que sobra do `select` cai antes do pedido que ele empresta.
    let status = match select(Box::pin(pedido), Box::pin(espera)).await {
        Either::Left((Ok(r), _)) => Some(r.status_code()),
        Either::Left((Err(_), _)) => None,
        Either::Right(_) => {
            parar.abort();
            None
        }
    };
    status
}

pub async fn rota(env: &Env) -> Result<Response> {
    let alvos: BTreeMap<String, String> = crate::text(env, "ALVOS").and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    let status = join_all(alvos.values().map(|u| status_de(u))).await;
    let pares: Vec<(String, Option<u16>)> = alvos.keys().cloned().zip(status).collect();
    crate::json_response(200, relatorio(&pares))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn alvo<'a>(r: &'a Value, nome: &str) -> &'a Value {
        r["alvos"].as_array().unwrap().iter().find(|a| a["nome"] == nome).unwrap()
    }

    #[test]
    fn cada_status_diz_onde_parou() {
        assert_eq!(situacao(Some(200)), "no_ar");
        assert_eq!(situacao(Some(401)), "no_ar");
        assert_eq!(situacao(Some(502)), "servico_fora");
        assert_eq!(situacao(Some(504)), "servico_fora");
        assert_eq!(situacao(Some(530)), "tunel_fora");
        assert_eq!(situacao(Some(500)), "erro");
        assert_eq!(situacao(None), "sem_resposta");
    }

    #[test]
    fn tudo_no_ar() {
        let r = relatorio(&[("AUPP".into(), Some(200)), ("livros".into(), Some(401))]);
        assert_eq!(r["resumo"], "Tudo no ar");
        assert_eq!(alvo(&r, "livros")["texto"], "No ar");
    }

    #[test]
    fn todos_sem_tunel_e_o_pc() {
        let r = relatorio(&[("AUPP".into(), Some(530)), ("loja".into(), Some(530)), ("livros".into(), None)]);
        assert_eq!(r["resumo"], "PC desligado ou sem internet");
    }

    #[test]
    fn um_so_fora_e_o_servico_dele() {
        let r = relatorio(&[("AUPP".into(), Some(200)), ("loja".into(), Some(502)), ("livros".into(), Some(530))]);
        assert_eq!(r["resumo"], "Fora: loja e livros");
        assert_eq!(alvo(&r, "loja")["texto"], "Serviço parado no PC");
        assert_eq!(alvo(&r, "livros")["texto"], "Túnel parado");
        assert_eq!(alvo(&r, "loja")["status"], 502);
        assert_eq!(alvo(&r, "AUPP")["ok"], true);
    }
}
