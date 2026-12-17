//! O que a Dinzo diz e as telas mostram sem perguntar de novo a ela: a carteira de investimentos
//! (`InvestmentsCache`), o painel (faturas, assinaturas, perfil: `DashboardCache`) e as conexões
//! (`ConnectionsCache`). Guardadas na `space_prefs` de cada espaço (`dinzo:carteira`, `dinzo:painel`,
//! `dinzo:conexoes`), no formato JSON que o app já lê; vão aos aparelhos como qualquer mudança.

use chrono::{Local, NaiveDate};
use rusqlite::Connection;
use serde_json::{Value, json};

use super::api::{Dinzo, ErroDinzo};
use super::aplicar::com_corretoras;
use super::config::BancosDoDia;
use super::dinheiro::DinheiroDoDia;
use super::modelos::{Conexao, Investimento};
use super::pessoas::Pessoas;
use crate::bancos::Erro;

pub const CARTEIRA: &str = "dinzo:carteira";
pub const PAINEL: &str = "dinzo:painel";
pub const CONEXOES: &str = "dinzo:conexoes";

/// Dias de faturas que o painel lê (`DashboardData.billsDays`).
const DIAS_DE_FATURAS: i64 = 30;

/// Guarda [valor] em [chave] da `space_prefs`.
pub fn guardar(con: &Connection, chave: &str, valor: &Value) -> Result<(), Erro> {
    con.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (chave, valor.to_string()))?;
    Ok(())
}

/// O que está guardado em [chave].
pub fn ler(con: &Connection, chave: &str) -> Result<Option<Value>, Erro> {
    let texto: Option<String> = con.query_row("SELECT value FROM space_prefs WHERE key = ?1", [chave], |r| r.get(0)).ok().flatten();
    Ok(texto.and_then(|t| serde_json::from_str(&t).ok()))
}

/// `DinzoConnection.toJson` de cada uma.
pub fn conexoes_json(conexoes: &[Conexao]) -> Value {
    Value::Array(
        conexoes
            .iter()
            .map(|c| json!({"id": c.id, "connector_name": c.banco, "status": c.status, "accounts": c.contas.iter().map(|a| json!({"id": a})).collect::<Vec<_>>()}))
            .collect(),
    )
}

fn agora_iso() -> String {
    Local::now().naive_local().format("%Y-%m-%dT%H:%M:%S%.6f").to_string()
}

/// `DashboardCache.refresh`: faturas dos cartões que este servidor vê, assinaturas e perfil.
pub async fn painel(dinzo: &Dinzo, aqui_ve: impl Fn(Option<&str>) -> bool) -> Result<Value, ErroDinzo> {
    let contas = dinzo.contas_brutas().await?;
    let hoje = Local::now().date_naive();
    let mut faturas = serde_json::Map::new();
    for a in &contas {
        if a["type"] != "CREDIT" || a["archived"] == true {
            continue;
        }
        let Some(id) = a["id"].as_str() else { continue };
        if !aqui_ve(Some(id)) {
            continue;
        }
        faturas.insert(id.into(), Value::Array(dinzo.faturas(id, hoje, hoje + chrono::Duration::days(DIAS_DE_FATURAS)).await?));
    }
    let assinaturas: Vec<Value> = dinzo.assinaturas().await?.into_iter().filter(|s| aqui_ve(s["account_id"].as_str())).collect();
    Ok(json!({"bills": faturas, "accounts": contas, "subscriptions": assinaturas, "me": dinzo.eu().await?, "fetchedAt": agora_iso()}))
}

/// `InvestmentsCache.refresh`: cada posição com as movimentações (um pedido por posição), onde está, os proventos
/// de 12 meses e os saldos das contas.
pub async fn carteira(dinzo: &Dinzo, bancos: &BancosDoDia, pessoas_json: Option<&str>) -> Result<(Value, Vec<Investimento>, Vec<Conexao>), ErroDinzo> {
    let conexoes = dinzo.conexoes().await?;
    let pessoas = Pessoas::de(pessoas_json, &conexoes);
    let contas = dinzo.contas().await?;
    let mut posicoes = Vec::new();
    for id in dinzo.ids_dos_investimentos().await? {
        posicoes.push(Investimento::de(&dinzo.investimento(&id).await?));
    }
    com_corretoras(dinzo, &mut posicoes).await;
    let hoje = Local::now().date_naive();
    let ha_um_ano =
        NaiveDate::from_ymd_opt(chrono::Datelike::year(&hoje) - 1, chrono::Datelike::month(&hoje), chrono::Datelike::day(&hoje).min(28)).unwrap_or(hoje);
    let proventos = dinzo.proventos(ha_um_ano, hoje).await?;
    let dd = DinheiroDoDia {
        bancos,
        pessoas: &pessoas,
        enviados: Vec::new(),
        principal: super::pessoas::PRINCIPAL.into(),
    };
    let s = dd.saldos(&contas, &posicoes, None, hoje);
    let j = json!({
        "investments": posicoes.iter().map(|p| p.bruto.clone()).collect::<Vec<_>>(),
        "history": [],
        "income": proventos,
        "bankBalance": s.banco,
        "cardDebt": s.cartoes,
        "accounts": contas.iter().map(|c| c.bruto.clone()).collect::<Vec<_>>(),
        "balancesComplete": s.completo(),
        "fetchedAt": agora_iso(),
    });
    Ok((j, posicoes, conexoes))
}

/// As posições guardadas na carteira (com as movimentações), para as ordens da corretora numa sincronização rápida.
pub fn posicoes_guardadas(con: &Connection) -> Result<Vec<Investimento>, Erro> {
    Ok(ler(con, CARTEIRA)?
        .and_then(|j| j["investments"].as_array().map(|l| l.iter().map(Investimento::de).collect()))
        .unwrap_or_default())
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn guarda_e_le_e_as_posicoes_voltam_com_as_movimentacoes() {
        let (_d, con) = crate::metodos::teste::banco();
        let carteira = json!({"investments": [{"id": "i1", "asset_key": "k", "name": "CDB", "type": "FIXED_INCOME", "balance": 10.5,
            "transactions": [{"id": "m", "type": "BUY", "date": "2026-01-02", "amount": 10.0}]}], "history": [], "income": [],
            "bankBalance": 1.0, "cardDebt": 0.0, "accounts": [], "balancesComplete": true, "fetchedAt": "2026-12-16T10:00:00.000000"});
        guardar(&con, CARTEIRA, &carteira).unwrap();
        assert_eq!(ler(&con, CARTEIRA).unwrap().unwrap(), carteira);
        let p = posicoes_guardadas(&con).unwrap();
        assert_eq!((p[0].saldo, p[0].movimentos.len()), (10.5, 1));
        assert_eq!(
            conexoes_json(&[Conexao {
                id: "c".into(),
                banco: Some("Nubank".into()),
                status: "UPDATED".into(),
                contas: vec!["a".into()]
            }])[0]["accounts"][0]["id"],
            "a"
        );
    }
}
