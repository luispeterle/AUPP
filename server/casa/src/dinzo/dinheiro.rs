//! O dinheiro do dia (`lib/dinzo/daily-money.dart`: `DailyMoney`, e `lib/people/person-wallets.dart`):
//! quanto há nos bancos, o que está a caminho de uma aplicação, e o ajuste do mês que põe a carteira Investir em dia
//! com os bancos.

use std::collections::BTreeMap;

use chrono::{Datelike, NaiveDate};
use rusqlite::{Connection, OptionalExtension};
use serde_json::{Map, Value, json};

use super::catalogo;
use super::config::BancosDoDia;
use super::modelos::{Conta, Investimento};
use super::motor::ACaminho;
use super::pessoas::Pessoas;
use crate::bancos::Erro;
use crate::metodos::util::inserir;

/// `dinzo_id` dos ajustes do mês (`adjustmentPrefix`).
pub const PREFIXO_AJUSTE: &str = "livre:ajuste:";
/// Dias que o dinheiro enviado é esperado (`inTransitDays`).
pub const DIAS_A_CAMINHO: i64 = 10;
/// `Wallet.toInvestName` e o ícone dela (`FontAwesomeIcons.seedling`).
pub const NOME_INVESTIR: &str = "Investir";
pub const ICONE_INVESTIR: i64 = 62680;
/// O fuso dos lançamentos que o servidor cria.
pub const FUSO: &str = "America/Sao_Paulo";

/// `Category.adjustment()`, `investment()` e `withdrawal()` como o app grava (gerados do Dart).
pub fn categoria_ajuste() -> Map<String, Value> {
    json!({"name": "Ajuste", "category_type": 2, "last_used": null, "record_count": null, "color": "255:144:164:174", "is_archived": 0, "icon_emoji": null, "sort_order": 0, "parent_name": null, "icon": 61918}).as_object().unwrap().clone()
}

pub fn categoria_aporte() -> Map<String, Value> {
    json!({"name": "Aporte", "category_type": 2, "last_used": null, "record_count": null, "color": "255:38:166:154", "is_archived": 0, "icon_emoji": null, "sort_order": 0, "parent_name": null, "icon": 61953}).as_object().unwrap().clone()
}

pub fn categoria_resgate() -> Map<String, Value> {
    json!({"name": "Resgate", "category_type": 2, "last_used": null, "record_count": null, "color": "255:128:203:196", "is_archived": 0, "icon_emoji": null, "sort_order": 0, "parent_name": null, "icon": 62656}).as_object().unwrap().clone()
}

/// `productOf` (`investments-analytics.dart`).
pub fn produto(inv: &Investimento) -> &'static str {
    if inv.nome.to_lowercase().starts_with("cofrinho") {
        return "Cofrinho";
    }
    match inv.subtipo.as_deref().unwrap_or("").to_uppercase().as_str() {
        "CDB" => return "CDB",
        "LCI" => return "LCI",
        "LCA" => return "LCA",
        "TREASURY" => return "Tesouro",
        "REAL_ESTATE_FUND" => return "FII",
        _ => {}
    }
    match inv.tipo.to_uppercase().as_str() {
        "MUTUAL_FUND" => "Fundo",
        "EQUITY" => "Ações",
        "ETF" => "ETF",
        "SECURITY" => "Previdência",
        "FIXED_INCOME" => "Renda fixa",
        "COE" => "COE",
        "CRYPTO" | "CRYPTOCURRENCY" => "Cripto",
        _ => "Outros",
    }
}

/// O nome da instituição de uma posição (`Institution.of(...).name`).
pub fn instituicao(inv: &Investimento) -> String {
    if inv.nome.to_lowercase().starts_with("cofrinho") {
        return "Mercado Pago".into();
    }
    let banco = catalogo::banco_em(inv.corretora.as_deref().unwrap_or(""))
        .or_else(|| catalogo::banco_em(inv.emissor.as_deref().unwrap_or("")))
        .or_else(|| catalogo::banco_em(&inv.nome));
    if let Some(b) = banco {
        return b.nome.into();
    }
    let rotulo = inv.emissor.as_deref().unwrap_or("").trim().to_lowercase();
    if rotulo.is_empty() {
        return "Outros".into();
    }
    rotulo
        .split(' ')
        .map(|w| {
            let mut c = w.chars();
            match c.next() {
                Some(p) => p.to_uppercase().collect::<String>() + c.as_str(),
                None => String::new(),
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// `DinzoBalances`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Saldos {
    pub banco: f64,
    pub nas_corretoras: f64,
    pub cartoes: f64,
    pub aplicado: f64,
    pub sem_saldo: Vec<String>,
    pub a_caminho: Vec<ACaminho>,
}

impl Saldos {
    pub fn completo(&self) -> bool {
        self.sem_saldo.is_empty()
    }

    pub fn em_transito(&self) -> f64 {
        self.a_caminho.iter().map(|m| m.valor).sum()
    }

    /// `money`: o que as carteiras dividem.
    pub fn dinheiro(&self) -> f64 {
        self.banco + self.nas_corretoras + self.aplicado + self.em_transito() - self.cartoes
    }

    /// `spendable`.
    pub fn gastavel(&self) -> f64 {
        self.banco - self.cartoes
    }
}

/// O que o dinheiro do dia sabe: os bancos do dia, as pessoas e o que a última sincronização viu sair.
pub struct DinheiroDoDia<'a> {
    pub bancos: &'a BancosDoDia,
    pub pessoas: &'a Pessoas,
    /// `_sent` (guardado no servidor, não mais no aparelho).
    pub enviados: Vec<ACaminho>,
    /// A pessoa principal deste banco.
    pub principal: String,
}

impl DinheiroDoDia<'_> {
    /// `isMoney`: a posição é dinheiro do dia no banco dela.
    pub fn e_dinheiro(&self, inv: &Investimento) -> bool {
        let dona = self.pessoas.dona_da_posicao(inv);
        let chave = if dona == self.principal { instituicao(inv) } else { format!("{dona}|{}", instituicao(inv)) };
        self.bancos.guarda_produto(&chave, produto(inv))
    }

    /// `inTransit`: o que saiu e o banco ainda não mostra como posição.
    pub fn a_caminho(&self, invs: &[Investimento], hoje: NaiveDate, pessoa: Option<&str>) -> Vec<ACaminho> {
        let desde = hoje - chrono::Duration::days(DIAS_A_CAMINHO);
        let mut grupos: BTreeMap<(String, String), Vec<&ACaminho>> = BTreeMap::new();
        for m in &self.enviados {
            if m.desde < desde {
                continue;
            }
            if let Some(p) = pessoa {
                if m.pessoa.as_deref().unwrap_or(&self.principal) != p {
                    continue;
                }
            }
            grupos.entry((m.banco.clone(), m.produto.clone())).or_default().push(m);
        }
        let mut resultado = Vec::new();
        for ((banco, prod), movs) in grupos {
            let primeiro = movs.iter().map(|m| m.desde).min().unwrap();
            let enviado: f64 = movs.iter().map(|m| m.valor).sum();
            let chegou: f64 = invs
                .iter()
                .filter(|i| !i.arquivado && self.e_dinheiro(i) && instituicao(i) == banco && mesmo_tipo(&prod, produto(i)) && comprado_desde(i, primeiro))
                .map(|i| i.saldo.max(pago_desde(i, primeiro)))
                .sum();
            if chegou >= enviado * 0.98 {
                continue;
            }
            resultado.push(ACaminho {
                banco,
                produto: prod,
                desde: primeiro,
                valor: enviado - chegou,
                pessoa: pessoa.map(str::to_string),
            });
        }
        resultado
    }

    /// `positionsOf`.
    pub fn da_pessoa(&self, invs: &[Investimento], pessoa: &str) -> Vec<Investimento> {
        invs.iter().filter(|i| self.pessoas.dona_da_posicao(i) == pessoa).cloned().collect()
    }

    /// `parkedIn`.
    pub fn parado(&self, invs: &[Investimento]) -> f64 {
        invs.iter().filter(|i| !i.arquivado && self.e_dinheiro(i)).map(|i| i.saldo).sum()
    }

    /// `canSplit`: sem saber de quem é cada coisa, as carteiras Investir esperam.
    pub fn pode_dividir(&self, invs: &[Investimento], conexoes_conhecidas: bool) -> bool {
        !self.pessoas.varias() || (conexoes_conhecidas && invs.iter().all(|i| i.arquivado || i.corretora.is_none() || i.conexao().is_some()))
    }

    /// `balances`.
    pub fn saldos(&self, contas: &[Conta], invs: &[Investimento], pessoa: Option<&str>, hoje: NaiveDate) -> Saldos {
        let invs = match pessoa {
            Some(p) => self.da_pessoa(invs, p),
            None => invs.to_vec(),
        };
        let mut s = Saldos::default();
        for a in contas {
            if a.arquivada || a.fora_dos_totais {
                continue;
            }
            if pessoa.is_some_and(|p| self.pessoas.dona_da_conta(Some(&a.id)) != p) {
                continue;
            }
            let dona = self.pessoas.dona_da_conta(Some(&a.id));
            let do_dia = a.cartao() || self.bancos.guarda_conta(a, (dona != self.principal).then_some(dona.as_str()));
            let Some(saldo) = a.saldo else {
                // Corretora quase nunca tem muito parado: sem o saldo dela os totais ainda valem.
                if do_dia {
                    s.sem_saldo.push(a.banco.clone().unwrap_or_else(|| a.titulo.clone()));
                }
                continue;
            };
            if a.cartao() {
                s.cartoes += saldo;
            } else if do_dia {
                s.banco += saldo;
            } else {
                s.nas_corretoras += saldo;
            }
        }
        s.aplicado = self.parado(&invs);
        s.a_caminho = self.a_caminho(&invs, hoje, pessoa);
        s
    }
}

/// `_sameKind`.
fn mesmo_tipo(enviado: &str, guardado: &str) -> bool {
    enviado == guardado || (enviado == "Ações" && matches!(guardado, "ETF" | "FII"))
}

fn data(texto: &str) -> Option<NaiveDate> {
    NaiveDate::parse_from_str(texto.get(..10)?, "%Y-%m-%d").ok()
}

/// `_boughtSince`.
fn comprado_desde(inv: &Investimento, dia: NaiveDate) -> bool {
    let de = dia - chrono::Duration::days(1);
    inv.compra
        .iter()
        .chain(inv.movimentos.iter().filter(|m| m.tipo == "BUY").map(|m| &m.data))
        .filter_map(|d| data(d))
        .any(|d| d >= de)
}

/// `_paidSince`.
fn pago_desde(inv: &Investimento, dia: NaiveDate) -> f64 {
    let de = dia - chrono::Duration::days(1);
    inv.movimentos
        .iter()
        .filter(|m| m.tipo == "BUY" && data(&m.data).is_some_and(|d| d >= de))
        .map(|m| m.valor.unwrap_or(0.0))
        .sum()
}

// O que lê e grava no banco do espaço.

/// `started`: a primeira sincronização já trouxe algo.
pub fn comecou(con: &Connection) -> Result<bool, Erro> {
    Ok(con
        .query_row("SELECT 1 FROM records WHERE dinzo_id IS NOT NULL AND dinzo_id NOT LIKE 'livre:%' LIMIT 1", [], |_| Ok(()))
        .optional()?
        .is_some())
}

/// `startedFor`.
pub fn comecou_para(con: &Connection, pessoa: &str) -> Result<bool, Erro> {
    Ok(con
        .query_row(
            "SELECT 1 FROM records r JOIN wallets w ON r.wallet_id = w.id WHERE r.dinzo_id IS NOT NULL AND r.dinzo_id NOT LIKE 'livre:%' AND w.person = ?1 LIMIT 1",
            [pessoa],
            |_| Ok(()),
        )
        .optional()?
        .is_some())
}

/// `adjustedSince`: o mês do primeiro ajuste de [pessoa] (nenhuma = a principal).
pub fn ajustado_desde(con: &Connection, pessoa: Option<&str>) -> Result<Option<NaiveDate>, Erro> {
    let id: Option<String> = match pessoa {
        None => {
            con.query_row("SELECT MIN(dinzo_id) FROM records WHERE dinzo_id GLOB ?1", [format!("{PREFIXO_AJUSTE}[0-9][0-9][0-9][0-9]-[0-9][0-9]")], |r| {
                r.get(0)
            })?
        }
        Some(p) => con.query_row("SELECT MIN(dinzo_id) FROM records WHERE dinzo_id LIKE ?1", [format!("{PREFIXO_AJUSTE}{p}:%")], |r| r.get(0))?,
    };
    Ok(id.and_then(|i| {
        let m = i.get(i.len().checked_sub(7)?..)?;
        let (a, mes) = m.split_once('-')?;
        NaiveDate::from_ymd_opt(a.parse().ok()?, mes.parse().ok()?, 1)
    }))
}

/// `adjustmentId`.
pub fn id_do_ajuste(pessoa: Option<&str>, mes: NaiveDate) -> String {
    let m = format!("{}-{:02}", mes.year(), mes.month());
    match pessoa {
        None => format!("{PREFIXO_AJUSTE}{m}"),
        Some(p) => format!("{PREFIXO_AJUSTE}{p}:{m}"),
    }
}

/// Uma carteira lida do banco, com o saldo até [ate].
#[derive(Debug, Clone)]
pub struct Carteira {
    pub id: i64,
    pub nome: String,
    pub inicial: f64,
    pub saldo: f64,
    pub investir: bool,
    pub arquivada: bool,
    pub padrao: bool,
    pub pessoa: Option<String>,
}

pub fn carteiras(con: &Connection, ate: Option<i64>) -> Result<Vec<Carteira>, Erro> {
    let filtro = |c: &str| ate.map(|t| format!("AND {c}.datetime <= {t}")).unwrap_or_default();
    let sql = format!(
        "SELECT w.id, w.name, w.initial_amount, w.kind, w.is_archived, w.is_default, w.person, COALESCE(SUM(r.value), 0) + COALESCE((SELECT SUM(ABS(t.value)) \
         FROM records t WHERE t.transfer_wallet_id = w.id {}), 0) + w.initial_amount AS balance FROM wallets w LEFT JOIN records r ON r.wallet_id = w.id {} \
         GROUP BY w.id ORDER BY w.sort_order",
        filtro("t"),
        filtro("r")
    );
    let mut st = con.prepare(&sql)?;
    let lista = st
        .query_map([], |r| {
            Ok(Carteira {
                id: r.get(0)?,
                nome: r.get(1)?,
                inicial: r.get::<_, Option<f64>>(2)?.unwrap_or(0.0),
                investir: r.get::<_, Option<String>>(3)?.as_deref() == Some("toInvest"),
                arquivada: r.get::<_, Option<i64>>(4)? == Some(1),
                padrao: r.get::<_, Option<i64>>(5)? == Some(1),
                pessoa: r.get(6)?,
                saldo: r.get::<_, Option<f64>>(7)?.unwrap_or(0.0),
            })
        })?
        .collect::<rusqlite::Result<_>>()?;
    Ok(lista)
}

/// `PersonWallets.toInvestOf`.
pub fn carteira_investir(con: &Connection, pessoa: Option<&str>) -> Result<Option<i64>, Erro> {
    Ok(carteiras(con, None)?.into_iter().find(|w| w.investir && !w.arquivada && w.pessoa.as_deref() == pessoa).map(|w| w.id))
}

/// A carteira padrão de [pessoa] (nenhuma = a principal).
pub fn carteira_padrao(con: &Connection, pessoa: Option<&str>) -> Result<Option<i64>, Erro> {
    Ok(con
        .query_row("SELECT id FROM wallets WHERE is_default = 1 AND person IS ?1 LIMIT 1", [pessoa], |r| r.get(0))
        .optional()?)
}

fn carteira_nova(nome: &str, investir: bool, ordem: usize, pessoa: Option<&str>, padrao: bool) -> Map<String, Value> {
    json!({"name": nome, "color": null, "icon": if investir { Value::from(ICONE_INVESTIR) } else { Value::Null }, "icon_emoji": null, "initial_amount": 0.0,
        "is_archived": 0, "is_default": padrao as i64, "is_predefined": 0, "sort_order": ordem, "kind": if investir { "toInvest" } else { "normal" }, "person": pessoa})
    .as_object()
    .unwrap()
    .clone()
}

/// `PersonWallets.ensure`: a carteira padrão e a Investir de outra pessoa; devolve a padrão.
pub fn garantir_carteiras(con: &Connection, pessoa: Option<&str>, nome: &str) -> Result<Option<i64>, Erro> {
    let Some(p) = pessoa else { return carteira_padrao(con, None) };
    let mut todas = carteiras(con, None)?;
    if !todas.iter().any(|w| w.pessoa.as_deref() == Some(p) && w.padrao) {
        inserir(con, "wallets", &carteira_nova(&format!("Carteira de {nome}"), false, todas.len(), Some(p), true), "")?;
        todas = carteiras(con, None)?;
    }
    if !todas.iter().any(|w| w.pessoa.as_deref() == Some(p) && w.investir) {
        inserir(con, "wallets", &carteira_nova(&format!("Para investir de {nome}"), true, todas.len(), Some(p), false), "")?;
    }
    carteira_padrao(con, Some(p))
}

/// `reconcile`: a carteira Investir passa a ter o que sobra do [dinheiro] depois das outras; na primeira vez
/// ([gastavel] dado) a padrão começa no que dá para gastar. A diferença de cada mês vira o lançamento de ajuste.
#[allow(clippy::too_many_arguments)]
pub fn conciliar(
    con: &Connection, dinheiro: f64, pessoa: Option<&str>, nome: &str, gastavel: Option<f64>, hoje: NaiveDate, totais: &[String],
) -> Result<(), Erro> {
    if pessoa.is_none() && carteira_padrao(con, None)?.is_none() {
        return Ok(());
    }
    let Some(padrao) = garantir_carteiras(con, pessoa, nome)? else { return Ok(()) };
    let ate = hoje.and_hms_opt(23, 59, 59).unwrap().and_utc().timestamp_millis();
    let delas =
        |con: &Connection| -> Result<Vec<Carteira>, Erro> { Ok(carteiras(con, Some(ate))?.into_iter().filter(|w| w.pessoa.as_deref() == pessoa).collect()) };
    let mut lista = delas(con)?;
    if !lista.iter().any(|w| w.investir && !w.arquivada) {
        inserir(con, "wallets", &carteira_nova(NOME_INVESTIR, true, lista.len(), pessoa, false), "")?;
    }
    if let Some(g) = gastavel {
        let atual = lista.iter().find(|w| w.id == padrao).map(|w| w.saldo).unwrap_or(0.0);
        con.execute("UPDATE wallets SET initial_amount = initial_amount + ?1 WHERE id = ?2", (g - atual, padrao))?;
    }
    lista = delas(con)?;
    let chave = |n: &str| n.trim().to_lowercase();
    let escolhidas: Vec<String> = totais.iter().map(|n| chave(n)).collect();
    let nos_totais = |w: &Carteira| if escolhidas.is_empty() { w.id == padrao } else { escolhidas.contains(&chave(&w.nome)) };
    let mut investir: Option<&Carteira> = None;
    let mut ocupado = 0.0;
    for w in &lista {
        if w.investir && !w.arquivada && investir.is_none() {
            investir = Some(w);
        } else if w.id == padrao || !nos_totais(w) {
            // As outras de gastar (dinheiro vivo, vale) não estão nos bancos de onde [dinheiro] vem.
            ocupado += w.saldo;
        }
    }
    let Some(investir) = investir else { return Ok(()) };
    let diferenca = dinheiro - ocupado - investir.saldo;
    if diferenca.abs() < 0.005 {
        return Ok(());
    }
    if gastavel.is_some() {
        con.execute("UPDATE wallets SET initial_amount = initial_amount + ?1 WHERE id = ?2", (diferenca, investir.id))?;
        return Ok(());
    }
    ajustar(con, investir.id, diferenca, hoje, pessoa)
}

/// `_adjust`: soma [diferenca] ao ajuste do mês (cria, muda ou apaga).
fn ajustar(con: &Connection, carteira: i64, diferenca: f64, hoje: NaiveDate, pessoa: Option<&str>) -> Result<(), Erro> {
    crate::metodos::categorias::garantir(con, &categoria_ajuste())?;
    let id = id_do_ajuste(pessoa, hoje);
    let existente: Option<(i64, f64)> = con
        .query_row("SELECT id, value FROM records WHERE dinzo_id = ?1 LIMIT 1", [&id], |r| Ok((r.get(0)?, r.get::<_, Option<f64>>(1)?.unwrap_or(0.0))))
        .optional()?;
    let valor = ((existente.map(|e| e.1).unwrap_or(0.0) + diferenca) * 100.0).round() / 100.0;
    if let Some((rid, _)) = existente {
        if valor.abs() < 0.005 {
            con.execute("DELETE FROM records WHERE id = ?1", [rid])?;
        } else {
            con.execute("UPDATE records SET value = ?1, wallet_id = ?2 WHERE id = ?3", (valor, carteira, rid))?;
        }
        return Ok(());
    }
    let quando = NaiveDate::from_ymd_opt(hoje.year(), hoje.month(), 1)
        .unwrap()
        .and_hms_opt(12, 0, 0)
        .unwrap()
        .and_utc()
        .timestamp_millis();
    let registro = json!({"id": null, "title": format!("Ajuste de {:02}/{}", hoje.month(), hoje.year()), "value": valor, "datetime": quando, "timezone": FUSO,
        "category_name": "Ajuste", "category_type": 2, "description": "Diferença entre o dinheiro nos bancos e as carteiras: juros, e o que faltou lançar.",
        "recurrence_id": null, "wallet_id": carteira, "transfer_wallet_id": null, "dinzo_id": id, "dinzo_snapshot": null, "estimate_link": null,
        "refund_link": null, "budget_group": null});
    inserir(con, "records", registro.as_object().unwrap(), "")?;
    Ok(())
}

#[cfg(test)]
mod testes {
    use super::*;

    fn hoje() -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 11, 20).unwrap()
    }

    fn mov(banco: &str, produto: &str, dia: u32, valor: f64) -> ACaminho {
        ACaminho {
            banco: banco.into(),
            produto: produto.into(),
            desde: NaiveDate::from_ymd_opt(2026, 11, dia).unwrap(),
            valor,
            pessoa: None,
        }
    }

    fn tesouro(saldo: f64, compra: &str) -> Investimento {
        Investimento::de(&json!({"id": compra, "asset_key": format!("tesouro-{compra}"), "name": "Tesouro Selic 2031", "type": "FIXED_INCOME",
            "sub_type": "TREASURY", "balance": saldo, "purchase_date": compra, "broker": "Nubank"}))
    }

    fn cdb(saldo: f64, comprado: f64) -> Investimento {
        Investimento::de(&json!({"id": format!("cdb-{comprado}"), "asset_key": "cdb", "name": "CDB - NU FINANCEIRA S.A.", "type": "FIXED_INCOME",
            "sub_type": "CDB", "balance": saldo, "purchase_date": "2026-11-17", "broker": "Nubank",
            "transactions": [{"id": "b", "type": "BUY", "date": "2026-11-17", "amount": comprado}]}))
    }

    fn a_caminho(enviados: Vec<ACaminho>, invs: &[Investimento], hoje: NaiveDate) -> Vec<ACaminho> {
        let (bancos, pessoas) = (BancosDoDia::default(), Pessoas::default());
        let pessoas = if pessoas.todas.is_empty() { Pessoas::de(None, &[]) } else { pessoas };
        DinheiroDoDia {
            bancos: &bancos,
            pessoas: &pessoas,
            enviados,
            principal: "eu".into(),
        }
        .a_caminho(invs, hoje, None)
    }

    fn primeiro() -> ACaminho {
        mov("Nubank", "Tesouro", 18, 9918.49)
    }

    fn segundo() -> ACaminho {
        mov("Nubank", "Tesouro", 19, 607.55)
    }

    #[test]
    fn nothing_shown_yet_all_of_it() {
        let c = a_caminho(vec![primeiro(), segundo()], &[], hoje());
        assert_eq!(c.len(), 1);
        assert!((c[0].valor - 10526.04).abs() < 1e-6);
        assert_eq!(c[0].desde, NaiveDate::from_ymd_opt(2026, 11, 18).unwrap());
    }

    #[test]
    fn the_position_shows_at_its_price_of_the_day_nothing_left() {
        assert!(a_caminho(vec![primeiro(), segundo()], &[tesouro(10530.10, "2026-11-18")], hoje()).is_empty());
    }

    #[test]
    fn only_part_shows_the_rest_is_still_on_its_way() {
        let c = a_caminho(vec![primeiro(), segundo()], &[tesouro(9920.0, "2026-11-18")], hoje());
        assert!((c[0].valor - 606.04).abs() < 1e-6);
    }

    #[test]
    fn a_position_from_before_does_not_count_as_the_new_one() {
        let c = a_caminho(vec![primeiro()], &[tesouro(5000.0, "2026-03-02")], hoje());
        assert!((c[0].valor - 9918.49).abs() < 1e-6);
    }

    #[test]
    fn each_cdb_shows_on_its_own_the_one_missing_is_on_its_way() {
        let c = a_caminho(vec![mov("Nubank", "CDB", 18, 3176.37), mov("Nubank", "CDB", 18, 10000.0)], &[cdb(3176.42, 3176.37)], hoje());
        assert!((c[0].valor - 9999.95).abs() < 1e-6);
    }

    #[test]
    fn a_cdb_redeemed_in_part_has_still_arrived() {
        assert!(a_caminho(vec![mov("Nubank", "CDB", 18, 10000.0)], &[cdb(4000.0, 10000.0)], hoje()).is_empty());
    }

    #[test]
    fn the_money_counts_it() {
        let s = Saldos {
            banco: 100.0,
            a_caminho: a_caminho(vec![primeiro()], &[], hoje()),
            ..Default::default()
        };
        assert!((s.dinheiro() - 10018.49).abs() < 1e-6);
    }

    #[test]
    fn after_10_days_it_is_waited_for_no_more() {
        assert!(a_caminho(vec![primeiro()], &[], NaiveDate::from_ymd_opt(2026, 12, 1).unwrap()).is_empty());
    }

    #[test]
    fn conciliar_comeca_pelos_saldos_e_depois_ajusta_o_mes() {
        let (_d, con) = crate::metodos::teste::banco();
        con.execute(
            "INSERT INTO wallets (name, is_default, is_predefined, sort_order, kind, initial_amount) VALUES ('Conta corrente', 1, 1, 0, 'normal', 0)",
            [],
        )
        .unwrap();
        // Primeira vez: R$ 1.000 nos bancos, R$ 300 para gastar.
        conciliar(&con, 1000.0, None, "Eu", Some(300.0), hoje(), &[]).unwrap();
        let w = carteiras(&con, None).unwrap();
        let investir = w.iter().find(|c| c.investir).unwrap();
        assert_eq!((w[0].saldo, investir.saldo), (300.0, 700.0));
        // Depois: mais R$ 12,50 nos bancos sem lançamento → ajuste do mês na Investir.
        conciliar(&con, 1012.5, None, "Eu", None, hoje(), &[]).unwrap();
        let (titulo, valor, id): (String, f64, String) = con
            .query_row("SELECT title, value, dinzo_id FROM records WHERE dinzo_id LIKE 'livre:ajuste:%'", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .unwrap();
        assert_eq!((titulo.as_str(), valor, id.as_str()), ("Ajuste de 11/2026", 12.5, "livre:ajuste:2026-11"));
        assert_eq!(ajustado_desde(&con, None).unwrap(), NaiveDate::from_ymd_opt(2026, 11, 1));
        // Voltou ao que era: o ajuste some.
        conciliar(&con, 1000.0, None, "Eu", None, hoje(), &[]).unwrap();
        let n: i64 = con.query_row("SELECT count(*) FROM records", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
    }
}
