//! O que a Dinzo responde, lido como `dinzo-models.dart` e `dinzo-taxes.dart` leem. Os campos que a Dinzo pode
//! omitir têm o mesmo valor padrão do app.

use serde_json::Value;

fn texto(j: &Value, k: &str) -> Option<String> {
    j.get(k).and_then(Value::as_str).map(str::to_string)
}

fn numero(j: &Value, k: &str) -> Option<f64> {
    j.get(k).and_then(Value::as_f64)
}

fn sim(j: &Value, k: &str) -> Option<bool> {
    j.get(k).and_then(Value::as_bool)
}

/// `DinzoTransaction`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Transacao {
    pub id: String,
    pub projetada: bool,
    pub data: String,
    pub tipo: String,
    pub status: String,
    pub valor: f64,
    pub descricao: String,
    pub descricao_original: Option<String>,
    pub notas: Option<String>,
    pub conta: String,
    pub categoria: Option<String>,
    pub parcela_atual: Option<i64>,
    pub parcelas: Option<i64>,
    pub escondida: bool,
    pub cartao: Option<String>,
}

impl Transacao {
    pub fn de(j: &Value) -> Transacao {
        let parcela = j.get("installment");
        Transacao {
            id: texto(j, "id").unwrap_or_default(),
            projetada: sim(j, "projected").unwrap_or(false),
            data: texto(j, "date").unwrap_or_default(),
            tipo: texto(j, "type").unwrap_or_default(),
            status: texto(j, "status").unwrap_or_else(|| "POSTED".into()),
            valor: numero(j, "amount").unwrap_or(0.0),
            descricao: texto(j, "description").unwrap_or_default(),
            descricao_original: texto(j, "original_description"),
            notas: texto(j, "notes"),
            conta: texto(j, "account_id").unwrap_or_default(),
            categoria: texto(j, "category_id"),
            parcela_atual: parcela.and_then(|p| p.get("current")).and_then(Value::as_i64),
            parcelas: parcela.and_then(|p| p.get("total")).and_then(Value::as_i64),
            escondida: sim(j, "hide_from_results").unwrap_or(false),
            cartao: texto(j, "card_number"),
        }
    }

    pub fn debito(&self) -> bool {
        self.tipo == "DEBIT"
    }

    pub fn parcelada(&self) -> bool {
        self.parcela_atual.is_some() && self.parcelas.is_some()
    }
}

/// `DinzoAccount`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Conta {
    pub id: String,
    pub tipo: String,
    pub subtipo: Option<String>,
    pub titulo: String,
    pub saldo: Option<f64>,
    pub arquivada: bool,
    pub fora_dos_totais: bool,
    pub banco: Option<String>,
    pub limite: Option<f64>,
    pub finais: Vec<String>,
    pub bruto: Value,
}

impl Conta {
    pub fn de(j: &Value) -> Conta {
        Conta {
            id: texto(j, "id").unwrap_or_default(),
            tipo: texto(j, "type").unwrap_or_default(),
            subtipo: texto(j, "sub_type"),
            titulo: texto(j, "title").unwrap_or_default().trim().to_string(),
            saldo: numero(j, "balance"),
            arquivada: sim(j, "archived").unwrap_or(false),
            fora_dos_totais: sim(j, "exclude_from_totals").unwrap_or(false),
            banco: j.get("open_finance").and_then(|o| texto(o, "connector_name")),
            limite: j.get("credit").and_then(|c| numero(c, "limit")),
            finais: j
                .get("card_finals")
                .and_then(Value::as_array)
                .map(|l| {
                    l.iter()
                        .filter(|f| !f.is_null())
                        .map(|f| match f {
                            Value::String(s) => s.trim().to_string(),
                            outro => outro.to_string().trim().to_string(),
                        })
                        .filter(|f| !f.is_empty())
                        .collect()
                })
                .unwrap_or_default(),
            bruto: j.clone(),
        }
    }

    pub fn cartao(&self) -> bool {
        self.tipo == "CREDIT"
    }

    /// O nome que o app mostra (`displayName`): alguns cartões têm outro nome na Dinzo.
    pub fn nome_mostrado(titulo: &str) -> String {
        match titulo.to_lowercase().as_str() {
            "bandeirado" => "Carbon Black".into(),
            "croma-platinum" => "Ultravioleta".into(),
            _ => titulo.into(),
        }
    }
}

/// `DinzoCategory`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Categoria {
    pub id: String,
    pub titulo: String,
    pub pai: Option<String>,
    pub cor: Option<String>,
}

impl Categoria {
    pub fn de(j: &Value) -> Categoria {
        Categoria {
            id: texto(j, "id").unwrap_or_default(),
            titulo: texto(j, "title").unwrap_or_default(),
            pai: texto(j, "parent_id"),
            cor: texto(j, "color_hex"),
        }
    }
}

/// `DinzoConnection`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Conexao {
    pub id: String,
    pub banco: Option<String>,
    pub status: String,
    pub contas: Vec<String>,
}

impl Conexao {
    pub fn de(j: &Value) -> Conexao {
        Conexao {
            id: texto(j, "id").unwrap_or_default(),
            banco: texto(j, "connector_name"),
            status: texto(j, "status").unwrap_or_default(),
            contas: j
                .get("accounts")
                .and_then(Value::as_array)
                .map(|l| l.iter().filter_map(|a| texto(a, "id")).collect())
                .unwrap_or_default(),
        }
    }
}

/// `DinzoInvestmentMovement`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Movimento {
    pub id: String,
    pub tipo: String,
    pub data: String,
    pub valor: Option<f64>,
    pub liquido: Option<f64>,
}

impl Movimento {
    pub fn de(j: &Value) -> Movimento {
        Movimento {
            id: texto(j, "id").unwrap_or_default(),
            tipo: texto(j, "type").unwrap_or_default(),
            data: texto(j, "date").unwrap_or_default(),
            valor: numero(j, "amount"),
            liquido: numero(j, "net_amount"),
        }
    }
}

/// `DinzoInvestment`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Investimento {
    pub chave: String,
    pub nome: String,
    pub tipo: String,
    pub saldo: f64,
    pub isento: Option<bool>,
    pub arquivado: bool,
    pub compra: Option<String>,
    pub movimentos: Vec<Movimento>,
    pub taxa: Option<f64>,
    pub tipo_taxa: Option<String>,
    pub taxa_fixa: Option<f64>,
    pub subtipo: Option<String>,
    pub emissor: Option<String>,
    pub codigo: Option<String>,
    pub vencimento: Option<String>,
    pub taxa_12_meses: Option<f64>,
    pub corretora: Option<String>,
    pub bruto: Value,
}

impl Investimento {
    pub fn de(j: &Value) -> Investimento {
        Investimento {
            chave: texto(j, "asset_key").or_else(|| texto(j, "id")).unwrap_or_default(),
            nome: texto(j, "name").unwrap_or_default().trim().to_string(),
            tipo: texto(j, "type").unwrap_or_default(),
            saldo: numero(j, "balance").unwrap_or(0.0),
            isento: sim(j, "tax_exempt"),
            arquivado: sim(j, "archived").unwrap_or(false),
            compra: texto(j, "purchase_date"),
            movimentos: j.get("transactions").and_then(Value::as_array).map(|l| l.iter().map(Movimento::de).collect()).unwrap_or_default(),
            taxa: numero(j, "rate"),
            tipo_taxa: texto(j, "rate_type"),
            taxa_fixa: numero(j, "fixed_annual_rate"),
            subtipo: texto(j, "sub_type"),
            emissor: texto(j, "issuer"),
            codigo: texto(j, "code"),
            vencimento: texto(j, "due_date"),
            taxa_12_meses: numero(j, "last_twelve_months_rate"),
            corretora: texto(j, "broker"),
            bruto: j.clone(),
        }
    }

    /// A conexão da corretora (`connectionId`).
    pub fn conexao(&self) -> Option<String> {
        texto(&self.bruto, "broker_connection")
    }
}
