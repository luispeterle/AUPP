//! As recorrentes que já venceram viram lançamentos (`lib/services/recurrent-record-service.dart`:
//! `generateRecurrentRecordsFromDateTime` e `_updateRecurrentRecords`). Só as normais: as estimativas (tag
//! `Estimativa`) nunca são gravadas, e as futuras o app mostra sem gravar.

use std::collections::HashMap;

use chrono::{DateTime, Datelike, Duration, NaiveDate, NaiveDateTime, TimeZone, Timelike, Utc};
use chrono_tz::Tz;
use rusqlite::Transaction;
use serde_json::{Value, json};

use crate::bancos::Erro;
use crate::metodos::lancamentos::inserir_lote;
use crate::metodos::util::linhas;

/// A tag das estimativas (`DinzoSyncService.estimateTag`).
pub const ESTIMATIVA: &str = "Estimativa";

/// Uma recorrente como está no banco (`RecurrentRecordPattern`), com o que a geração usa.
#[derive(Debug, Clone, Default)]
pub struct Padrao {
    pub id: String,
    pub inicio_utc: i64,
    pub fuso: String,
    pub valor: Option<f64>,
    pub titulo: Option<String>,
    pub descricao: Option<String>,
    pub categoria: Option<String>,
    pub tipo_categoria: Option<i64>,
    pub ultima_utc: Option<i64>,
    /// `RecurrentPeriod.index`.
    pub periodo: Option<i64>,
    pub tags: Vec<String>,
    pub fim_utc: Option<i64>,
    pub carteira: Option<i64>,
    pub transferencia: Option<i64>,
    pub intervalo: Option<i64>,
    /// `CustomIntervalUnit.index`.
    pub unidade: Option<i64>,
    pub codigos: HashMap<String, String>,
}

impl Padrao {
    pub fn da_linha(r: &Value) -> Padrao {
        Padrao {
            id: r["id"].as_str().unwrap_or("").into(),
            inicio_utc: r["datetime"].as_i64().unwrap_or(0),
            fuso: r["timezone"].as_str().unwrap_or(crate::dinzo::dinheiro::FUSO).into(),
            valor: r["value"].as_f64(),
            titulo: r["title"].as_str().map(str::to_string),
            descricao: r["description"].as_str().map(str::to_string),
            categoria: r["category_name"].as_str().map(str::to_string),
            tipo_categoria: r["category_type"].as_i64(),
            ultima_utc: r["last_update"].as_i64(),
            periodo: r["recurrent_period"].as_i64(),
            tags: r["tags"]
                .as_str()
                .map(|t| t.split(',').map(str::trim).filter(|t| !t.is_empty()).map(str::to_string).collect())
                .unwrap_or_default(),
            fim_utc: r["end_date"].as_i64(),
            carteira: r["wallet_id"].as_i64(),
            transferencia: r["transfer_wallet_id"].as_i64(),
            intervalo: r["custom_interval_value"].as_i64(),
            unidade: r["custom_interval_unit"].as_i64(),
            codigos: r["payment_codes"].as_str().and_then(|t| serde_json::from_str(t).ok()).unwrap_or_default(),
        }
    }

    fn tz(&self) -> Tz {
        self.fuso.parse().unwrap_or(chrono_tz::America::Sao_Paulo)
    }

    /// `occurrenceKey`: o dia local.
    fn chave(dia: &DateTime<Tz>) -> String {
        dia.format("%Y-%m-%d").to_string()
    }

    fn pulada(&self, ocorrencia: &DateTime<Tz>) -> bool {
        self.codigos.contains_key(&format!("pular:{}", Self::chave(ocorrencia)))
    }

    /// `valueFor`: o que o código daquela ocorrência pede, senão o valor da recorrente.
    pub fn valor_de(&self, ocorrencia: &DateTime<Tz>) -> Option<f64> {
        let chave = Self::chave(ocorrencia);
        let proprio = self.codigos.get(&chave);
        let quanto = proprio.and_then(|c| valor_do_codigo(c).or_else(|| self.codigos.get(&format!("valor:{chave}")).and_then(|v| v.parse().ok())));
        match (quanto, self.valor) {
            (Some(q), Some(v)) if self.transferencia.is_none() => Some(if v < 0.0 { -q } else { q }),
            _ => self.valor,
        }
    }

    fn data_de(&self, prefixo: &str, ocorrencia: &DateTime<Tz>) -> Option<NaiveDate> {
        let v = self.codigos.get(&format!("{prefixo}{}", Self::chave(ocorrencia)))?;
        NaiveDate::parse_from_str(v.get(..10)?, "%Y-%m-%d").ok()
    }

    /// `_shownDate`: o dia em que foi paga, ou o vencimento do código, na hora da ocorrência.
    fn mostrada(&self, ocorrencia: &DateTime<Tz>, paga: bool) -> DateTime<Tz> {
        let dia = paga.then(|| self.data_de("pago:", ocorrencia)).flatten().or_else(|| self.data_de("data:", ocorrencia));
        match dia {
            None => *ocorrencia,
            Some(d) => local(&self.tz(), d, ocorrencia.hour(), ocorrencia.minute(), ocorrencia.second()),
        }
    }
}

/// `PixCode.amountOf`: o valor que um Pix ou boleto pede; nenhum se não diz.
pub fn valor_do_codigo(codigo: &str) -> Option<f64> {
    let c = codigo.trim();
    if c.starts_with("000201") {
        let mut i = 0;
        while i + 4 <= c.len() {
            let id = c.get(i..i + 2)?;
            let n: usize = c.get(i + 2..i + 4)?.parse().ok()?;
            if i + 4 + n > c.len() {
                return None;
            }
            if id == "54" {
                let v: f64 = c.get(i + 4..i + 4 + n)?.parse().ok()?;
                return (v > 0.0).then_some(v);
            }
            i += 4 + n;
        }
        return None;
    }
    let digitos: String = c.chars().filter(|ch| !matches!(ch, ' ' | '.' | '-') && !ch.is_whitespace()).collect();
    let barras = barras(&digitos)?;
    let centavos = if barras.starts_with('8') {
        if !matches!(barras.as_bytes()[2], b'6' | b'8') {
            return None;
        }
        &barras[4..15]
    } else {
        &barras[9..19]
    };
    let v = centavos.parse::<i64>().ok()? as f64 / 100.0;
    (v > 0.0).then_some(v)
}

/// `_barcodeOf`: os 44 dígitos do código de barras, da linha digitável ou das barras.
fn barras(d: &str) -> Option<String> {
    if !d.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    match d.len() {
        44 => Some(d.to_string()),
        48 => Some((0..48).step_by(12).map(|i| &d[i..i + 11]).collect()),
        47 => Some(format!("{}{}{}{}{}{}", &d[0..4], &d[32..33], &d[33..], &d[4..9], &d[10..20], &d[21..31])),
        _ => None,
    }
}

fn local(tz: &Tz, dia: NaiveDate, h: u32, m: u32, s: u32) -> DateTime<Tz> {
    let ingenua = NaiveDateTime::new(dia, chrono::NaiveTime::from_hms_opt(h, m, s).unwrap());
    tz.from_local_datetime(&ingenua).earliest().unwrap_or_else(|| tz.from_utc_datetime(&ingenua))
}

fn no_fuso(utc_ms: i64, tz: &Tz) -> DateTime<Tz> {
    DateTime::<Utc>::from_timestamp_millis(utc_ms).unwrap_or_default().with_timezone(tz)
}

/// Uma ocorrência gerada: o dia mostrado e o da própria ocorrência (o que guarda o `last_update`).
#[derive(Debug, Clone, PartialEq)]
pub struct Ocorrencia {
    pub valor: Option<f64>,
    pub mostrada_utc: i64,
    pub ocorrencia_utc: i64,
}

/// `generateRecurrentRecordsFromDateTime`: as ocorrências depois da última guardada até [ate].
pub fn gerar(p: &Padrao, ate_utc: i64) -> Vec<Ocorrencia> {
    let tz = p.tz();
    let inicio = no_fuso(p.inicio_utc, &tz);
    let fim = no_fuso(p.fim_utc.filter(|f| *f < ate_utc).unwrap_or(ate_utc), &tz);
    let mut novas = Vec::new();
    let ocorrencia = |d: DateTime<Tz>| Ocorrencia {
        valor: p.valor_de(&d),
        mostrada_utc: p.mostrada(&d, true).timestamp_millis(),
        ocorrencia_utc: d.timestamp_millis(),
    };
    let ultima = match p.ultima_utc {
        Some(u) => no_fuso(u, &tz),
        None => {
            // Sem nenhuma guardada: a primeira é o início.
            novas.push((inicio, ocorrencia(inicio)));
            inicio
        }
    };
    if fim < ultima {
        return Vec::new();
    }
    let passo = match (p.periodo, p.unidade, p.intervalo) {
        (Some(0), _, _) => Some((1, false)),
        (Some(1), _, _) => Some((7, false)),
        (Some(2), _, _) => Some((1, true)),
        (Some(3), _, _) => Some((14, false)),
        (Some(4), _, _) => Some((3, true)),
        (Some(5), _, _) => Some((4, true)),
        (Some(6), _, _) => Some((12, true)),
        (Some(7), _, _) => Some((28, false)),
        (Some(8), Some(u), Some(v)) if v > 0 => Some(match u {
            0 => (v, false),
            1 => (v * 7, false),
            2 => (v, true),
            _ => (v * 12, true),
        }),
        _ => None,
    };
    if let Some((n, meses)) = passo {
        let (h, m, s) = (inicio.hour(), inicio.minute(), inicio.second());
        // Toda ocorrência fica na grade do início (início + k períodos), contada do início: um início mudado
        // depois move as que ainda vêm.
        let em = |k: i64| -> DateTime<Tz> {
            if !meses {
                return local(&tz, inicio.date_naive() + Duration::days(k * n), h, m, s);
            }
            let total = inicio.month0() as i64 + k * n;
            let (ano, mes) = (inicio.year() + (total / 12) as i32, (total % 12) as u32 + 1);
            // Dia 31 num mês mais curto: o último dia dele.
            let dia = NaiveDate::from_ymd_opt(ano, mes, inicio.day())
                .unwrap_or_else(|| NaiveDate::from_ymd_opt(if mes == 12 { ano + 1 } else { ano }, mes % 12 + 1, 1).unwrap() - Duration::days(1));
            local(&tz, dia, h, m, s)
        };
        let passados = if meses {
            (ultima.year() - inicio.year()) as i64 * 12 + ultima.month() as i64 - inicio.month() as i64
        } else {
            (ultima.date_naive() - inicio.date_naive()).num_days()
        };
        let mut k = if passados <= 0 { 0 } else { passados / n };
        while k > 0 && em(k - 1) > ultima {
            k -= 1;
        }
        while em(k) <= ultima {
            k += 1;
        }
        loop {
            let proxima = em(k);
            k += 1;
            if proxima > fim {
                break;
            }
            novas.push((proxima, ocorrencia(proxima)));
        }
    }
    // As tiradas à mão (editadas num item próprio, ou apagadas sozinhas) não voltam.
    novas.into_iter().filter(|(d, _)| !p.pulada(d)).map(|(_, o)| o).collect()
}

/// As contas que vencem em [hoje] (`DueBills` do app, só o dia), pelos títulos: despesa paga por boleto ou Pix (a tag,
/// o código do dia ou o Pix padrão), no dia mostrado (o vencimento do código), sem pular nem "Já paguei". Conta do
/// início da recorrente, não da última guardada: a de hoje já pode estar guardada. Para o aviso do dia (`avisos`).
pub fn vencem_hoje(padroes: &[Padrao], hoje: NaiveDate) -> Vec<String> {
    let mut v = Vec::new();
    for p in padroes {
        if p.tags.iter().any(|t| t == ESTIMATIVA) || p.transferencia.is_some() || !p.valor.is_some_and(|x| x < 0.0) {
            continue;
        }
        let tz = p.tz();
        let por_tag = p.tags.iter().any(|t| t == "Boleto" || t == "Pix");
        let pix = p.codigos.get("pix:padrao").is_some_and(|c| !c.trim().is_empty());
        // Até 60 dias à frente: o vencimento do código pode trazer para hoje uma ocorrência seguinte.
        let ate = local(&tz, hoje + Duration::days(60), 23, 59, 59).timestamp_millis();
        let desde_o_inicio = Padrao { ultima_utc: None, ..p.clone() };
        let vence = gerar(&desde_o_inicio, ate).iter().any(|o| {
            let d = no_fuso(o.ocorrencia_utc, &tz);
            let chave = Padrao::chave(&d);
            p.mostrada(&d, false).date_naive() == hoje
                && !p.codigos.contains_key(&format!("pago:{chave}"))
                && (por_tag || pix || p.codigos.contains_key(&chave))
        });
        if vence {
            v.push(p.titulo.clone().or_else(|| p.descricao.clone()).unwrap_or_else(|| "Conta".into()));
        }
    }
    v
}

/// `_updateRecurrentRecords`: grava as que venceram até o fim de hoje ([fim_de_hoje_utc]) e anda o `last_update`.
/// Devolve quantos lançamentos entraram.
pub fn gravar_vencidas(tx: &Transaction, fim_de_hoje_utc: i64, ate_utc: i64) -> Result<usize, Erro> {
    let lista = linhas(tx, "SELECT * FROM recurrent_record_patterns", [])?;
    let mut total = 0;
    for linha in lista.as_array().unwrap() {
        let p = Padrao::da_linha(linha);
        if p.tags.iter().any(|t| t == ESTIMATIVA) {
            continue;
        }
        let todas = gerar(&p, ate_utc);
        let tz = p.tz();
        // Na ordem da recorrência: as passadas antes das futuras (a última guardada é onde a próxima começa).
        let primeira_futura = todas.iter().position(|o| p.mostrada(&no_fuso(o.ocorrencia_utc, &tz), false).timestamp_millis() > fim_de_hoje_utc);
        let passadas = &todas[..primeira_futura.unwrap_or(todas.len())];
        if passadas.is_empty() {
            continue;
        }
        let itens: Vec<Value> = passadas
            .iter()
            .map(|o| {
                json!({"record": {"id": null, "title": p.titulo, "value": o.valor, "datetime": o.mostrada_utc, "timezone": p.fuso,
                    "category_name": p.categoria, "category_type": p.tipo_categoria, "description": p.descricao, "recurrence_id": p.id,
                    "wallet_id": p.carteira, "transfer_wallet_id": p.transferencia, "dinzo_id": null, "dinzo_snapshot": null,
                    "estimate_link": null, "refund_link": null, "budget_group": null}, "tags": p.tags})
            })
            .collect();
        inserir_lote(tx, &itens, true)?;
        tx.execute("UPDATE recurrent_record_patterns SET last_update = ?1 WHERE id = ?2", (passadas.last().unwrap().ocorrencia_utc, &p.id))?;
        total += passadas.len();
    }
    Ok(total)
}

#[cfg(test)]
mod testes {
    use super::*;

    fn utc(a: i32, m: u32, d: u32, h: u32) -> i64 {
        Utc.with_ymd_and_hms(a, m, d, h, 0, 0).unwrap().timestamp_millis()
    }

    /// Como o teste do Dart: fuso de Viena, valor 1.
    fn padrao(inicio: i64, periodo: i64) -> Padrao {
        Padrao {
            id: "p".into(),
            inicio_utc: inicio,
            fuso: "Europe/Vienna".into(),
            valor: Some(1.0),
            periodo: Some(periodo),
            ..Default::default()
        }
    }

    fn dias(p: &Padrao, ate: i64) -> Vec<String> {
        gerar(p, ate).iter().map(|o| no_fuso(o.mostrada_utc, &p.tz()).format("%Y-%m-%d").to_string()).collect()
    }

    #[test]
    fn daily_recurrent_different_months() {
        let d = dias(&padrao(utc(2020, 2, 20, 0), 0), utc(2020, 3, 2, 0));
        assert_eq!(d.first().unwrap(), "2020-02-20");
        assert_eq!(d.len(), 12);
        assert_eq!(&d[9..], ["2020-02-29", "2020-03-01", "2020-03-02"]);
    }

    #[test]
    fn monthly_recurrent_same_year_strange_dates() {
        assert_eq!(dias(&padrao(utc(2020, 1, 30, 0), 2), utc(2020, 4, 25, 0)), ["2020-01-30", "2020-02-29", "2020-03-30"]);
    }

    #[test]
    fn monthly_recurrent_different_year() {
        let d = dias(&padrao(utc(2020, 2, 20, 0), 2), utc(2021, 2, 25, 0));
        assert_eq!((d.len(), d.last().unwrap().as_str()), (13, "2021-02-20"));
    }

    #[test]
    fn weekly_biweekly_fourweekly() {
        assert_eq!(dias(&padrao(utc(2020, 10, 1, 0), 1), utc(2020, 10, 15, 0)), ["2020-10-01", "2020-10-08", "2020-10-15"]);
        assert_eq!(dias(&padrao(utc(2020, 10, 1, 0), 3), utc(2020, 10, 30, 0)), ["2020-10-01", "2020-10-15", "2020-10-29"]);
        assert_eq!(dias(&padrao(utc(2020, 10, 1, 0), 7), utc(2020, 11, 30, 0)), ["2020-10-01", "2020-10-29", "2020-11-26"]);
        assert_eq!(
            dias(&padrao(utc(2020, 1, 15, 0), 7), utc(2020, 6, 30, 0)),
            ["2020-01-15", "2020-02-12", "2020-03-11", "2020-04-08", "2020-05-06", "2020-06-03"]
        );
    }

    #[test]
    fn three_four_and_twelve_months() {
        assert_eq!(dias(&padrao(utc(2020, 1, 5, 0), 4), utc(2020, 12, 30, 0)), ["2020-01-05", "2020-04-05", "2020-07-05", "2020-10-05"]);
        assert_eq!(dias(&padrao(utc(2020, 1, 5, 0), 5), utc(2020, 12, 30, 0)), ["2020-01-05", "2020-05-05", "2020-09-05"]);
        assert_eq!(dias(&padrao(utc(2020, 1, 5, 0), 6), utc(2022, 12, 30, 0)), ["2020-01-05", "2021-01-05", "2022-01-05"]);
    }

    #[test]
    fn weekly_a_changed_start_weekday_moves_the_next_occurrences() {
        let mut p = padrao(utc(2026, 10, 7, 10), 1);
        p.ultima_utc = Some(utc(2026, 10, 26, 10));
        assert_eq!(dias(&p, utc(2026, 11, 12, 12)), ["2026-10-28", "2026-11-04", "2026-11-11"]);
    }

    #[test]
    fn monthly_a_later_day_this_month_still_comes_this_month() {
        let mut p = padrao(utc(2026, 1, 20, 10), 2);
        p.ultima_utc = Some(utc(2026, 10, 5, 10));
        assert_eq!(dias(&p, utc(2026, 12, 25, 0)), ["2026-10-20", "2026-11-20", "2026-12-20"]);
    }

    #[test]
    fn a_start_moved_past_the_last_stored_one_begins_on_the_start() {
        let mut p = padrao(utc(2026, 12, 3, 10), 3);
        p.ultima_utc = Some(utc(2026, 10, 26, 10));
        assert_eq!(dias(&p, utc(2026, 12, 20, 0)), ["2026-12-03", "2026-12-17"]);
    }

    #[test]
    fn recurrent_pattern_in_the_future_must_return_no_records() {
        assert!(gerar(&padrao(utc(2020, 10, 1, 0), 0), utc(2020, 1, 30, 0)).is_empty());
    }

    #[test]
    fn custom_intervals() {
        let mut p = padrao(utc(2020, 1, 1, 0), 8);
        (p.unidade, p.intervalo) = (Some(0), Some(6));
        assert_eq!(dias(&p, utc(2020, 1, 20, 0)), ["2020-01-01", "2020-01-07", "2020-01-13", "2020-01-19"]);
        (p.unidade, p.intervalo) = (Some(1), Some(3));
        assert_eq!(dias(&p, utc(2020, 2, 15, 0)), ["2020-01-01", "2020-01-22", "2020-02-12"]);
        (p.unidade, p.intervalo) = (None, Some(3));
        assert_eq!(dias(&p, utc(2020, 2, 15, 0)), ["2020-01-01"]);
        (p.unidade, p.intervalo) = (Some(0), Some(0));
        assert_eq!(dias(&p, utc(2020, 2, 15, 0)), ["2020-01-01"]);
    }

    #[test]
    fn puladas_saem_e_o_codigo_da_o_valor() {
        let mut p = padrao(utc(2026, 1, 10, 12), 2);
        p.valor = Some(-100.0);
        p.codigos.insert("pular:2026-02-10".into(), "1".into());
        // Pix com valor 54 = 87.65.
        p.codigos
            .insert("2026-03-10".into(), "00020126330014br.gov.bcb.pix0111123456789015204000053039865405".replace("5405", "540587.65"));
        let g = gerar(&p, utc(2026, 3, 20, 0));
        let d: Vec<String> = g.iter().map(|o| no_fuso(o.mostrada_utc, &p.tz()).format("%m-%d").to_string()).collect();
        assert_eq!(d, ["01-10", "03-10"]);
        assert_eq!(g[1].valor, Some(-87.65));
    }

    /// Uma conta mensal no dia 10, de São Paulo, já com uma ocorrência guardada (o `last_update`).
    fn conta(titulo: &str) -> Padrao {
        let mut p = padrao(utc(2026, 1, 10, 15), 2);
        p.fuso = "America/Sao_Paulo".into();
        p.titulo = Some(titulo.into());
        p.valor = Some(-100.0);
        p.tags = vec!["Boleto".into()];
        p.ultima_utc = Some(utc(2026, 3, 10, 15));
        p
    }

    fn hoje(m: u32, d: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, m, d).unwrap()
    }

    #[test]
    fn vence_hoje_a_conta_do_dia_mesmo_ja_guardada() {
        assert_eq!(vencem_hoje(&[conta("Luz")], hoje(3, 10)), ["Luz"]);
        assert!(vencem_hoje(&[conta("Luz")], hoje(3, 11)).is_empty());
        assert_eq!(vencem_hoje(&[conta("Luz")], hoje(4, 10)), ["Luz"]);
    }

    #[test]
    fn nao_vence_a_pulada_nem_a_paga() {
        let mut p = conta("Luz");
        p.codigos.insert("pular:2026-04-10".into(), "1".into());
        assert!(vencem_hoje(std::slice::from_ref(&p), hoje(4, 10)).is_empty());
        let mut p = conta("Luz");
        p.codigos.insert("pago:2026-04-10".into(), "1".into());
        assert!(vencem_hoje(&[p], hoje(4, 10)).is_empty());
    }

    #[test]
    fn a_data_do_codigo_move_o_vencimento() {
        let mut p = conta("Luz");
        p.codigos.insert("data:2026-04-10".into(), "2026-04-13".into());
        assert!(vencem_hoje(std::slice::from_ref(&p), hoje(4, 10)).is_empty());
        assert_eq!(vencem_hoje(&[p], hoje(4, 13)), ["Luz"]);
    }

    #[test]
    fn so_despesa_paga_por_codigo() {
        let mut receita = conta("Salário");
        receita.valor = Some(100.0);
        let mut transferencia = conta("Poupança");
        transferencia.transferencia = Some(2);
        let mut sem_codigo = conta("Mercado");
        sem_codigo.tags.clear();
        let mut estimativa = conta("Cartão");
        estimativa.tags.push(ESTIMATIVA.into());
        assert!(vencem_hoje(&[receita, transferencia, sem_codigo, estimativa], hoje(4, 10)).is_empty());
        let mut pix = conta("Aluguel");
        pix.tags.clear();
        pix.codigos.insert("pix:padrao".into(), "chave@pix".into());
        let mut codigo = conta("Internet");
        codigo.tags.clear();
        codigo.codigos.insert("2026-04-10".into(), "34191790010104351004791020150008291070026000".into());
        assert_eq!(vencem_hoje(&[pix, codigo], hoje(4, 10)), ["Aluguel", "Internet"]);
    }

    #[test]
    fn grava_so_as_vencidas_uma_vez_e_anda_a_ultima() {
        let (_d, con) = crate::metodos::teste::banco();
        con.execute(
            "INSERT INTO recurrent_record_patterns (id, datetime, timezone, value, title, category_name, category_type, recurrent_period, tags) \
             VALUES ('aluguel', ?1, 'America/Sao_Paulo', -1200.0, 'Aluguel', 'Casa', 0, 2, 'casa')",
            [utc(2026, 9, 5, 15)],
        )
        .unwrap();
        con.execute(
            "INSERT INTO recurrent_record_patterns (id, datetime, timezone, value, title, recurrent_period, tags) VALUES ('prev', ?1, 'America/Sao_Paulo', 5000.0, 'Salário', 2, 'Estimativa')",
            [utc(2026, 9, 5, 15)],
        )
        .unwrap();
        let mut con = con;
        let tx = con.transaction().unwrap();
        // Hoje 16/12/2026: setembro a dezembro vencidos; janeiro é futuro.
        let n = gravar_vencidas(&tx, utc(2026, 12, 17, 2), utc(2027, 2, 1, 0)).unwrap();
        assert_eq!(n, 4);
        assert_eq!(gravar_vencidas(&tx, utc(2026, 12, 17, 2), utc(2027, 2, 1, 0)).unwrap(), 0);
        let tags: i64 = tx.query_row("SELECT count(*) FROM records_tags WHERE tag_name = 'casa'", [], |r| r.get(0)).unwrap();
        let estimativas: i64 = tx.query_row("SELECT count(*) FROM records WHERE recurrence_id = 'prev'", [], |r| r.get(0)).unwrap();
        assert_eq!((tags, estimativas), (4, 0));
    }
}
