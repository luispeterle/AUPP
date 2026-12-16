//! O que a pessoa escolheu para a sincronização (`dinzo-config.dart`: `DinzoConfig`) e os bancos do dia
//! (`daily-money.dart`: `DailyBanks`), lidos do JSON que o app guarda nas preferências.

use std::collections::{HashMap, HashSet};

use chrono::NaiveDate;
use serde_json::Value;

use super::catalogo;
use super::modelos::Conta;

/// `DinzoMerchantRule`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RegraDaLoja {
    pub categoria: Option<String>,
    pub carteira: Option<i64>,
}

/// `DinzoConfig`.
#[derive(Debug, Clone, PartialEq)]
pub struct Config {
    pub inicio: NaiveDate,
    pub meus_documentos: Vec<String>,
    pub mapa_de_categorias: HashMap<String, String>,
    pub regras_das_lojas: HashMap<String, RegraDaLoja>,
    pub ignoradas: HashSet<String>,
}

impl Default for Config {
    fn default() -> Config {
        Config {
            inicio: NaiveDate::from_ymd_opt(2020, 1, 1).unwrap(),
            meus_documentos: Vec::new(),
            mapa_de_categorias: HashMap::new(),
            regras_das_lojas: HashMap::new(),
            ignoradas: HashSet::new(),
        }
    }
}

impl Config {
    /// `fromJsonString` (um "startDate" antigo é ignorado de propósito).
    pub fn de_json(texto: Option<&str>) -> Config {
        let Some(j) = texto.and_then(|t| serde_json::from_str::<Value>(t).ok()) else { return Config::default() };
        let textos = |k: &str| j[k].as_array().map(|l| l.iter().filter_map(|v| v.as_str().map(str::to_string)).collect::<Vec<_>>()).unwrap_or_default();
        Config {
            meus_documentos: textos("selfIdentifiers"),
            mapa_de_categorias: j["categoryMap"]
                .as_object()
                .map(|m| m.iter().filter_map(|(k, v)| Some((k.clone(), v.as_str()?.to_string()))).collect())
                .unwrap_or_default(),
            regras_das_lojas: j["merchantRules"]
                .as_object()
                .map(|m| {
                    m.iter()
                        .map(|(k, v)| {
                            (
                                k.clone(),
                                RegraDaLoja {
                                    categoria: v["c"].as_str().map(str::to_string),
                                    carteira: v["w"].as_i64(),
                                },
                            )
                        })
                        .collect()
                })
                .unwrap_or_default(),
            ignoradas: textos("ignoredIds").into_iter().collect(),
            ..Config::default()
        }
    }

    /// `categoryKey`.
    pub fn chave_da_categoria(id: &str, tipo: i64) -> String {
        format!("{id}|{}", if tipo == 1 { "income" } else { "expense" })
    }
}

/// Corretoras e corretoras de cripto (`DailyBanks.brokers`): fora do dia a dia, salvo escolha.
const CORRETORAS: &[&str] = &[
    "BTG", "XP", "Rico", "Clear", "AUVP", "Modal", "Avenue", "Toro", "Genial", "Órama", "Warren", "Ágora", "Binance", "OKX",
];
pub const CORRETORAS_CRIPTO: &[&str] = &["Binance", "OKX"];

/// `DailyBanks`: a chave é o banco da pessoa principal, ou `pessoa|banco` de outra.
#[derive(Debug, Clone, Default)]
pub struct BancosDoDia {
    pub escolhas: HashMap<String, bool>,
    pub produtos: HashMap<String, HashMap<String, bool>>,
}

impl BancosDoDia {
    pub fn de_json(bancos: Option<&str>, produtos: Option<&str>) -> BancosDoDia {
        BancosDoDia {
            escolhas: bancos.and_then(|t| serde_json::from_str(t).ok()).unwrap_or_default(),
            produtos: produtos.and_then(|t| serde_json::from_str(t).ok()).unwrap_or_default(),
        }
    }

    /// `keyOf`: nenhuma pessoa (a principal) → só o banco.
    pub fn chave(banco: &str, pessoa: Option<&str>) -> String {
        match pessoa {
            None => banco.to_string(),
            Some(p) => format!("{p}|{banco}"),
        }
    }

    /// `bankOf`.
    pub fn banco_da_chave(chave: &str) -> &str {
        chave.split_once('|').map(|(_, b)| b).unwrap_or(chave)
    }

    /// `isDaily`.
    pub fn do_dia(&self, chave: &str) -> bool {
        self.escolhas.get(chave).copied().unwrap_or_else(|| !CORRETORAS.contains(&Self::banco_da_chave(chave)))
    }

    /// `holdsProduct`.
    pub fn guarda_produto(&self, chave: &str, produto: &str) -> bool {
        self.produtos.get(chave).and_then(|p| p.get(produto)).copied().unwrap_or_else(|| self.do_dia(chave))
    }

    /// `holdsAccount`: [dono] é a pessoa da conta (nenhuma = a principal).
    pub fn guarda_conta(&self, conta: &Conta, dono: Option<&str>) -> bool {
        let Some(conector) = &conta.banco else { return true };
        let banco = catalogo::banco_em(conector).map(|t| t.nome.to_string()).unwrap_or_else(|| conector.clone());
        self.do_dia(&Self::chave(&banco, dono))
    }
}
