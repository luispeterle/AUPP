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
use super::modelos::{Conexao, Conta, Investimento};
use super::pessoas::Pessoas;
use crate::bancos::Erro;

pub const CARTEIRA: &str = "dinzo:carteira";
pub const PAINEL: &str = "dinzo:painel";
pub const CONEXOES: &str = "dinzo:conexoes";
/// O nome dado a cada assinatura (`{id: nome}`; `dinzo.assinatura`).
pub const NOMES: &str = "dinzo:assinaturas:nomes";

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

/// Troca o nome da Dinzo pelo dado em cada assinatura de [painel] (o da Dinzo fica em `merchant_name_dinzo`).
pub fn com_nomes(con: &Connection, painel: &mut Value) -> Result<(), Erro> {
    let nomes = ler(con, NOMES)?.unwrap_or_else(|| json!({}));
    for s in painel["subscriptions"].as_array_mut().into_iter().flatten() {
        let dinzo = s.get("merchant_name_dinzo").or_else(|| s.get("merchant_name")).cloned().unwrap_or(Value::Null);
        let Some(o) = s.as_object_mut() else { continue };
        o.remove("merchant_name_dinzo");
        match o.get("id").and_then(Value::as_str).and_then(|id| nomes[id].as_str()) {
            Some(nome) => {
                let nome = nome.to_string();
                o.insert("merchant_name_dinzo".into(), dinzo);
                o.insert("merchant_name".into(), nome.into());
            }
            None => {
                o.insert("merchant_name".into(), dinzo);
            }
        }
    }
    Ok(())
}

/// `DinzoConnection.toJson` de cada uma.
/// As conexões que ficam em [espaco]: todas no principal; no espaço de outra pessoa, só as dela.
pub fn conexoes_do_espaco(conexoes: &[Conexao], pessoas: &Pessoas, espaco: &str) -> Vec<Conexao> {
    conexoes
        .iter()
        .filter(|c| espaco == super::pessoas::PRINCIPAL || !pessoas.varias() || pessoas.dona_da_conexao(&c.id) == espaco)
        .cloned()
        .collect()
}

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

/// `DashboardCache.refresh`: faturas e assinaturas só das contas da pessoa de [espaco], e o perfil.
pub async fn painel(dinzo: &Dinzo, pessoas: &Pessoas, espaco: &str) -> Result<Value, ErroDinzo> {
    let dela = super::pessoas::DoEspaco { pessoas, principal: espaco.into() };
    let aqui_ve = |conta: Option<&str>| dela.inclui(conta);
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
pub async fn carteira(
    dinzo: &Dinzo, bancos: &BancosDoDia, pessoas_json: Option<&str>, espaco: &str,
) -> Result<(Value, Vec<Investimento>, Vec<Conexao>), ErroDinzo> {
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
    let (j, posicoes) = montar_carteira(&pessoas, bancos, espaco, &contas, posicoes, proventos, hoje);
    Ok((j, posicoes, conexoes))
}

/// A carteira que fica em [espaco]: o principal (quem tem a chave da Dinzo) guarda tudo, e a visão de todos juntos
/// sai dele; o espaço de outra pessoa, só as posições, contas e proventos dela. Devolve também as posições que ficaram.
pub fn montar_carteira(
    pessoas: &Pessoas, bancos: &BancosDoDia, espaco: &str, contas: &[Conta], mut posicoes: Vec<Investimento>, mut proventos: Vec<Value>, hoje: NaiveDate,
) -> (Value, Vec<Investimento>) {
    let mut contas = contas.to_vec();
    if espaco != super::pessoas::PRINCIPAL && pessoas.varias() {
        posicoes.retain(|p| pessoas.dona_da_posicao(p) == espaco);
        contas.retain(|c| pessoas.dona_da_conta(Some(&c.id)) == espaco);
        let codigos: Vec<String> = posicoes.iter().filter_map(|p| p.codigo.as_ref().map(|c| c.to_uppercase())).collect();
        proventos.retain(|m| {
            let codigo = m["ticker"].as_str().or_else(|| m["code"].as_str()).unwrap_or("").to_uppercase();
            codigos.contains(&codigo)
        });
    }
    let dd = DinheiroDoDia {
        bancos,
        pessoas,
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
    (j, posicoes)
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

    use crate::dinzo::limite::Limitador;
    use axum::routing::get;
    use std::sync::Arc;

    /// Duas conexões (a do Luís e a da Ana), um cartão em cada e uma assinatura em cada.
    async fn dinzo_falsa() -> Dinzo {
        let rotas = axum::Router::new()
            .route(
                "/v1/accounts",
                get(|| async {
                    axum::Json(json!({"data": [
                        {"id": "cartao-eu", "type": "CREDIT", "title": "Nu"},
                        {"id": "cartao-ana", "type": "CREDIT", "title": "Nu da Ana"}
                    ]}))
                }),
            )
            .route("/v1/cards/{id}/bills", get(|| async { axum::Json(json!({"bills": []})) }))
            .route(
                "/v1/subscriptions",
                get(|| async {
                    axum::Json(json!({"data": [
                        {"id": "s-eu", "merchant_name": "Anthropic", "account_id": "cartao-eu"},
                        {"id": "s-ana", "merchant_name": "Claro", "account_id": "cartao-ana"}
                    ]}))
                }),
            )
            .route("/v1/me", get(|| async { axum::Json(json!({})) }));
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", ouvinte.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(ouvinte, rotas).await.unwrap() });
        Dinzo::nova("chave".into(), base, Arc::new(Limitador::default()))
    }

    #[test]
    fn carteira_de_outra_pessoa_so_com_o_dela() {
        let contas = vec![
            Conta::de(&json!({"id": "cartao-eu", "type": "CREDIT", "title": "Cartão Luís", "balance": 100.0})),
            Conta::de(&json!({"id": "cartao-ana", "type": "CREDIT", "title": "Cartão Ana", "balance": 30.0})),
        ];
        let posicoes = vec![
            Investimento::de(&json!({"id": "i-eu", "name": "PETR4", "type": "EQUITY", "balance": 500.0, "code": "PETR4", "broker_connection": "con1"})),
            Investimento::de(&json!({"id": "i-ana", "name": "ITSA4", "type": "EQUITY", "balance": 80.0, "code": "ITSA4", "broker_connection": "con2"})),
        ];
        let proventos = vec![json!({"ticker": "PETR4", "amount": 5.0}), json!({"ticker": "ITSA4", "amount": 1.0})];
        let bancos = BancosDoDia::default();
        let hoje = NaiveDate::from_ymd_opt(2026, 12, 17).unwrap();
        let ids =
            |j: &Value, k: &str, campo: &str| -> Vec<String> { j[k].as_array().unwrap().iter().map(|v| v[campo].as_str().unwrap().to_string()).collect() };
        let (ana, dela) = montar_carteira(&pessoas(), &bancos, "p-ana", &contas, posicoes.clone(), proventos.clone(), hoje);
        assert_eq!(ids(&ana, "investments", "id"), ["i-ana"]);
        assert_eq!(ids(&ana, "accounts", "id"), ["cartao-ana"]);
        assert_eq!(ids(&ana, "income", "ticker"), ["ITSA4"]);
        assert_eq!(ana["cardDebt"], 30.0);
        assert_eq!(dela.len(), 1);
        // O principal (quem tem a chave da Dinzo) guarda tudo: a visão de todos juntos sai dele.
        let (eu, _) = montar_carteira(&pessoas(), &bancos, "eu", &contas, posicoes, proventos, hoje);
        assert_eq!(ids(&eu, "investments", "id"), ["i-eu", "i-ana"]);
        assert_eq!(ids(&eu, "accounts", "id").len(), 2);
        assert_eq!(ids(&eu, "income", "ticker").len(), 2);
    }

    #[test]
    fn conexoes_de_outra_pessoa_so_as_dela() {
        let conexoes = vec![
            Conexao { id: "con1".into(), ..Default::default() },
            Conexao { id: "con2".into(), ..Default::default() },
        ];
        let ids = |l: Vec<Conexao>| l.into_iter().map(|c| c.id).collect::<Vec<_>>();
        assert_eq!(ids(conexoes_do_espaco(&conexoes, &pessoas(), "p-ana")), ["con2"]);
        assert_eq!(ids(conexoes_do_espaco(&conexoes, &pessoas(), "eu")), ["con1", "con2"]);
    }

    fn pessoas() -> Pessoas {
        let j = r#"{"pessoas":[{"id":"eu","nome":"Luís"},{"id":"p-ana","nome":"Ana"}],"conexoes":{"con2":"p-ana"}}"#;
        let conexoes = vec![
            Conexao {
                id: "con1".into(),
                contas: vec!["cartao-eu".into()],
                ..Default::default()
            },
            Conexao {
                id: "con2".into(),
                contas: vec!["cartao-ana".into()],
                ..Default::default()
            },
        ];
        Pessoas::de(Some(j), &conexoes)
    }

    #[tokio::test]
    async fn painel_de_cada_espaco_so_tem_as_contas_da_pessoa() {
        let d = dinzo_falsa().await;
        let p = pessoas();
        for (espaco, cartao, assinatura) in [("eu", "cartao-eu", "s-eu"), ("p-ana", "cartao-ana", "s-ana")] {
            let v = painel(&d, &p, espaco).await.unwrap();
            let faturas: Vec<&String> = v["bills"].as_object().unwrap().keys().collect();
            assert_eq!(faturas, [cartao], "{espaco}");
            let assinaturas: Vec<&str> = v["subscriptions"].as_array().unwrap().iter().map(|s| s["id"].as_str().unwrap()).collect();
            assert_eq!(assinaturas, [assinatura], "{espaco}");
        }
    }
}
