//! Ordens de um banco que não manda lançamentos à Dinzo (o Rico): só aparecem nas posições, como compras e vendas
//! (`lib/dinzo/broker-orders.dart`); e as compras da pessoa no cartão de outra (`lib/people/other-cards.dart`).

use std::collections::{HashMap, HashSet};

use chrono::NaiveDate;
use rusqlite::Connection;
use serde_json::{Map, Value, json};

use super::dinheiro::{FUSO, categoria_aporte, categoria_resgate, instituicao};
use super::modelos::{Investimento, Movimento, Transacao};
use crate::bancos::Erro;
use crate::metodos::categorias::garantir;
use crate::metodos::util::inserir;

/// `dinzo_id` das ordens (`BrokerOrders.prefix`).
pub const PREFIXO: &str = "livre:ordem:";

/// `BrokerOrder`.
#[derive(Debug, Clone)]
pub struct Ordem {
    pub posicao: Investimento,
    pub movimento: Movimento,
    pub banco: String,
}

impl Ordem {
    pub fn compra(&self) -> bool {
        self.movimento.tipo == "BUY"
    }

    /// `key`: o valor como o Dart escreve um número (`19.9`, `10.0`).
    pub fn chave(&self) -> String {
        let v = self.movimento.valor.unwrap_or(0.0);
        let valor = if v.fract() == 0.0 { format!("{v:.1}") } else { v.to_string() };
        format!("{PREFIXO}{}|{}|{}|{valor}", self.posicao.chave, self.movimento.data, self.movimento.tipo)
    }

    /// `record`: o aporte (ou o resgate) da carteira Investir.
    pub fn lancamento(&self, carteira: i64) -> Map<String, Value> {
        let dia = NaiveDate::parse_from_str(self.movimento.data.get(..10).unwrap_or(""), "%Y-%m-%d").unwrap_or_default();
        let valor = self.movimento.valor.unwrap_or(0.0);
        let ativo = self.posicao.codigo.clone().unwrap_or_else(|| self.posicao.nome.clone());
        let (verbo, categoria) = if self.compra() { ("Compra", "Aporte") } else { ("Venda", "Resgate") };
        json!({"id": null, "title": format!("{verbo} de {ativo} no {}", self.banco), "value": if self.compra() { -valor } else { valor },
            "datetime": dia.and_hms_opt(12, 0, 0).unwrap().and_utc().timestamp_millis(), "timezone": FUSO, "category_name": categoria, "category_type": 2,
            "description": format!("Ordem que o {} mostra só nos investimentos da Dinzo, sem lançamento na conta.", self.banco),
            "recurrence_id": null, "wallet_id": carteira, "transfer_wallet_id": null, "dinzo_id": self.chave(), "dinzo_snapshot": null,
            "estimate_link": null, "refund_link": null, "budget_group": null})
        .as_object()
        .unwrap()
        .clone()
    }
}

/// `BrokerOrders.of`: as ordens desde [desde], de posições que são investimento e de bancos sem lançamentos.
pub fn ordens(invs: &[Investimento], bancos_com_lancamentos: &HashSet<String>, desde: NaiveDate, e_dinheiro: impl Fn(&Investimento) -> bool) -> Vec<Ordem> {
    let de = desde.format("%Y-%m-%d").to_string();
    invs.iter()
        .filter(|p| !e_dinheiro(p))
        .flat_map(|p| {
            p.movimentos
                .iter()
                .filter(|m| (m.tipo == "BUY" || m.tipo == "SELL") && m.valor.unwrap_or(0.0) > 0.0 && m.data.get(..10).unwrap_or("") >= de.as_str())
                .map(move |m| Ordem {
                    posicao: p.clone(),
                    movimento: m.clone(),
                    banco: instituicao(p),
                })
        })
        .filter(|o| !bancos_com_lancamentos.contains(&o.banco))
        .collect()
}

/// `BrokerOrders.sync`: os lançamentos ficam iguais às [ordens]; devolve as linhas do histórico.
pub fn sincronizar(con: &Connection, ordens: &[Ordem], carteira_de: impl Fn(&Ordem) -> Option<i64>) -> Result<Vec<String>, Erro> {
    let existentes: HashMap<String, i64> = {
        let mut st = con.prepare("SELECT dinzo_id, id FROM records WHERE dinzo_id LIKE ?1")?;
        st.query_map([format!("{PREFIXO}%")], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?
    };
    let mut linhas = Vec::new();
    let mut queridas = HashSet::new();
    for o in ordens {
        queridas.insert(o.chave());
        let Some(carteira) = carteira_de(o) else { continue };
        if existentes.contains_key(&o.chave()) {
            continue;
        }
        garantir(con, &if o.compra() { categoria_aporte() } else { categoria_resgate() })?;
        let l = o.lancamento(carteira);
        inserir(con, "records", &l, "")?;
        con.execute("INSERT OR IGNORE INTO records_tags (record_id, tag_name) VALUES (?1, ?2)", (con.last_insert_rowid(), &o.banco))?;
        linhas.push(format!("+ {} {:.2}", l["title"].as_str().unwrap_or(""), l["value"].as_f64().unwrap_or(0.0)));
    }
    let orfas: Vec<i64> = existentes.iter().filter(|(k, _)| !queridas.contains(*k)).map(|(_, v)| *v).collect();
    if !orfas.is_empty() {
        for id in &orfas {
            con.execute("DELETE FROM records WHERE id = ?1", [id])?;
        }
        linhas.push(format!("− {} ordem(ns) que sumiram dos investimentos", orfas.len()));
    }
    Ok(linhas)
}

/// `OtherCards.key`: onde ficam, na `space_prefs` do espaço.
pub const CHAVE_OUTROS_CARTOES: &str = "outrosCartoes";

/// `OtherCards.update`: as [novas] na janela [de]..[ate], e o que estava fora dela.
pub fn guardar_outros_cartoes(con: &Connection, novas: &[Transacao], de: NaiveDate, ate: NaiveDate) -> Result<(), Erro> {
    let (de, ate) = (de.format("%Y-%m-%d").to_string(), ate.format("%Y-%m-%d").to_string());
    let antes: Option<String> = con.query_row("SELECT value FROM space_prefs WHERE key = ?1", [CHAVE_OUTROS_CARTOES], |r| r.get(0)).ok().flatten();
    let antigas: Vec<Value> = antes.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    let mut lista: Vec<Value> = antigas.into_iter().filter(|t| t["date"].as_str().is_some_and(|d| d < de.as_str() || d > ate.as_str())).collect();
    lista.extend(novas.iter().map(
        |t| json!({"id": t.id, "date": t.data, "type": t.tipo, "amount": t.valor, "description": t.descricao, "account_id": t.conta, "card_number": t.cartao}),
    ));
    if lista.is_empty() {
        con.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, NULL)", [CHAVE_OUTROS_CARTOES])?;
    } else {
        con.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (CHAVE_OUTROS_CARTOES, Value::Array(lista).to_string()))?;
    }
    Ok(())
}

#[cfg(test)]
mod testes {
    use super::*;

    const INVESTIR: i64 = 3;

    fn posicao(codigo: &str, corretora: &str, movimentos: Vec<Movimento>) -> Investimento {
        Investimento {
            chave: format!("ETF|code:{codigo}"),
            nome: codigo.into(),
            tipo: "ETF".into(),
            saldo: 21.76,
            codigo: Some(codigo.into()),
            corretora: Some(corretora.into()),
            movimentos,
            ..Default::default()
        }
    }

    fn mov(tipo: &str, data: &str, valor: f64) -> Movimento {
        Movimento {
            id: format!("{tipo}{data}"),
            tipo: tipo.into(),
            data: data.into(),
            valor: Some(valor),
            liquido: None,
        }
    }

    fn achar(invs: &[Investimento], com_lancamentos: &[&str]) -> Vec<Ordem> {
        ordens(invs, &com_lancamentos.iter().map(|s| s.to_string()).collect(), NaiveDate::from_ymd_opt(2026, 11, 1).unwrap(), |_| false)
    }

    #[test]
    fn a_bank_that_sends_no_entries_its_orders_come_from_its_positions() {
        let achadas = achar(
            &[posicao(
                "GOLD11",
                "Rico Investimentos",
                vec![mov("BUY", "2026-11-09", 19.9), mov("SELL", "2026-11-20", 10.0)],
            )],
            &[],
        );
        let l: Vec<_> = achadas.iter().map(|o| o.lancamento(INVESTIR)).collect();
        assert_eq!(l.iter().map(|r| r["title"].as_str().unwrap()).collect::<Vec<_>>(), ["Compra de GOLD11 no Rico", "Venda de GOLD11 no Rico"]);
        assert_eq!(l.iter().map(|r| r["value"].as_f64().unwrap()).collect::<Vec<_>>(), [-19.9, 10.0]);
        assert_eq!(l.iter().map(|r| r["category_name"].as_str().unwrap()).collect::<Vec<_>>(), ["Aporte", "Resgate"]);
        assert!(l.iter().all(|r| r["wallet_id"] == INVESTIR));
        assert!(l[0]["dinzo_id"].as_str().unwrap().starts_with(PREFIXO));
        assert_eq!(achadas[0].banco, "Rico");
    }

    #[test]
    fn a_bank_that_sends_entries_has_its_orders_there_none_here() {
        assert!(achar(&[posicao("BTCI11", "BTGPactual", vec![mov("BUY", "2026-11-09", 7.15)])], &["BTG"]).is_empty());
    }

    #[test]
    fn before_the_wallets_explain_each_month_it_is_in_their_balances() {
        assert!(achar(&[posicao("GOLD11", "Rico Investimentos", vec![mov("BUY", "2026-10-20", 19.9)])], &[]).is_empty());
    }

    #[test]
    fn a_position_kept_as_everyday_money_moves_no_money() {
        let p = [posicao("TESOURO", "Rico Investimentos", vec![mov("BUY", "2026-11-09", 100.0)])];
        assert!(ordens(&p, &HashSet::new(), NaiveDate::from_ymd_opt(2026, 11, 1).unwrap(), |_| true).is_empty());
    }

    #[test]
    fn sincronizar_cria_uma_vez_e_tira_a_que_sumiu() {
        let (_d, con) = crate::metodos::teste::banco();
        let achadas = achar(&[posicao("GOLD11", "Rico Investimentos", vec![mov("BUY", "2026-11-09", 19.9)])], &[]);
        assert_eq!(sincronizar(&con, &achadas, |_| Some(INVESTIR)).unwrap().len(), 1);
        assert!(sincronizar(&con, &achadas, |_| Some(INVESTIR)).unwrap().is_empty());
        let linhas = sincronizar(&con, &[], |_| Some(INVESTIR)).unwrap();
        assert_eq!(linhas, ["− 1 ordem(ns) que sumiram dos investimentos"]);
    }
}
