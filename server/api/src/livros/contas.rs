//! As contas do painel do crosspoint-sync (`app/src/readingHistory.js`, `Library.jsx`, `Stats.jsx`, `ui.jsx`),
//! sobre as respostas cruas dele. Os dias são os de São Paulo.

use std::collections::BTreeSet;

use base64::Engine;
use chrono::{DateTime, Datelike, NaiveDate, TimeZone, Timelike, Utc};
use chrono_tz::America::Sao_Paulo;
use serde::Deserialize;
use serde_json::Value;

/// O `tz` que o crosspoint pede: minutos a somar ao horário local para chegar ao UTC (`getTimezoneOffset()`).
pub const TZ: i32 = 180;

/// Um livro de `progress` (o que a biblioteca do painel lista).
#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Livro {
    pub document: String,
    pub title: Option<String>,
    pub author: Option<String>,
    pub filename: Option<String>,
    pub status: Option<String>,
    pub status_at: Option<i64>,
    pub percentage: Option<f64>,
    pub timestamp: Option<i64>,
    pub history_only: bool,
    pub cover_url: Option<String>,
    pub page_count: Option<i64>,
    pub moods: Vec<String>,
    pub genres: Vec<String>,
    pub content_warnings: Vec<String>,
    pub series: Option<String>,
    pub series_position: Option<f64>,
    pub release_year: Option<i64>,
    pub isbn: Option<String>,
    pub rating: Option<f64>,
    pub user_rating: Option<f64>,
    pub device: Option<String>,
    pub device_id: Option<String>,
}

impl Livro {
    /// O título, senão o nome do arquivo.
    pub fn nome(&self) -> String {
        [&self.title, &self.filename]
            .into_iter()
            .flatten()
            .map(|s| s.trim())
            .find(|s| !s.is_empty())
            .unwrap_or("Livro sem título")
            .to_string()
    }
}

/// A lista de `progress`.
pub fn livros(progress: &serde_json::Value) -> Vec<Livro> {
    serde_json::from_value::<Vec<Livro>>(progress["items"].clone()).unwrap_or_default()
}

#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct AtividadeLivro {
    pub document: String,
    pub started_at: Option<i64>,
    pub finished_at: Option<i64>,
    pub completed: bool,
    pub page_count: Option<i64>,
    pub pages_read: Option<f64>,
    pub days_to_finish: Option<i64>,
    pub start_manual: bool,
    pub finish_manual: bool,
}

#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct DiaLivro {
    pub document: String,
    pub pages: f64,
    pub syncs: i64,
    pub from: f64,
    pub to: f64,
    pub started: bool,
}

#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Dia {
    pub day: String,
    pub pages: f64,
    pub syncs: i64,
    pub books: Vec<DiaLivro>,
}

/// `stats/activity`.
#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Atividade {
    pub books: Vec<AtividadeLivro>,
    pub days: Vec<Dia>,
    pub reading_days: Vec<String>,
}

#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Diario {
    pub date: String,
    pub seconds: f64,
}

#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Aparelho {
    pub device: Option<String>,
}

/// `stats/summary`: o tempo medido pelos aparelhos.
#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Resumo {
    pub sessions: f64,
    pub seconds: f64,
    pub pages: f64,
    pub tod: Vec<f64>,
    pub dow: Vec<f64>,
    pub anchor_day: i64,
    pub history_b64: String,
    pub streak: i64,
    pub daily: Vec<Diario>,
    pub devices: Vec<Aparelho>,
}

impl Resumo {
    /// Há tempo de leitura medido que vale mostrar (`hasReadingTime`).
    pub fn tem_tempo(&self) -> bool {
        (!self.devices.is_empty() || self.daily.iter().any(|d| d.seconds > 0.0)) && self.seconds >= 60.0
    }
}

/// [resumo] (`stats/summary`) com o tempo das sessões medidas. O X3 manda sessões, que o resumo não soma; o tempo
/// por livro (`stats/activity/books`, em [livros]) já junta sessões e aparelhos. Por dia vale o maior entre o resumo
/// e a soma dos livros, para o mesmo minuto não contar duas vezes; a diferença entra no total e no dia da semana.
pub fn com_sessoes(resumo: &Value, livros: &[Value]) -> Value {
    use std::collections::BTreeMap;
    let mut por_dia: BTreeMap<String, f64> = BTreeMap::new();
    for resposta in livros {
        for livro in resposta["books"].as_array().into_iter().flatten() {
            for d in livro["days"].as_array().into_iter().flatten() {
                if let (Some(dia), Some(s)) = (d["day"].as_str(), d["seconds"].as_f64()) {
                    *por_dia.entry(dia.to_string()).or_default() += s;
                }
            }
        }
    }
    let mut diario: BTreeMap<String, f64> = BTreeMap::new();
    for d in resumo["daily"].as_array().into_iter().flatten() {
        if let Some(dia) = d["date"].as_str() {
            *diario.entry(dia.to_string()).or_default() += d["seconds"].as_f64().unwrap_or(0.0);
        }
    }
    let mut dow: Vec<f64> = (0..7).map(|i| resumo["dow"][i].as_f64().unwrap_or(0.0)).collect();
    let mut extra = 0.0;
    for (dia, s) in por_dia {
        let antes = diario.entry(dia.clone()).or_default();
        if s > *antes {
            let a_mais = s - *antes;
            *antes = s;
            extra += a_mais;
            if let Ok(data) = NaiveDate::parse_from_str(&dia, "%Y-%m-%d") {
                dow[data.weekday().num_days_from_monday() as usize] += a_mais;
            }
        }
    }
    let mut v = resumo.clone();
    v["seconds"] = serde_json::json!(resumo["seconds"].as_f64().unwrap_or(0.0) + extra);
    v["dow"] = serde_json::json!(dow);
    v["daily"] = diario.into_iter().map(|(date, seconds)| serde_json::json!({"date": date, "seconds": seconds})).collect();
    v
}

/// Uma meta de `account/reading-goals`.
#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Meta {
    pub year: i32,
    pub target: i64,
    pub completed: i64,
}

#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Metas {
    pub goals: Vec<Meta>,
}

/// Um grifo de `clippings`.
#[derive(Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct GrifoCru {
    pub document: String,
    pub id: String,
    pub chapter: Option<String>,
    pub text: String,
    pub note: Option<String>,
    pub created_at: Option<i64>,
}

pub fn de<T: serde::de::DeserializeOwned + Default>(v: &serde_json::Value) -> T {
    serde_json::from_value(v.clone()).unwrap_or_default()
}

fn epoca() -> NaiveDate {
    NaiveDate::from_ymd_opt(2000, 1, 1).unwrap()
}

/// O dia de hoje em São Paulo.
pub fn hoje_sp(agora: DateTime<Utc>) -> NaiveDate {
    agora.with_timezone(&Sao_Paulo).date_naive()
}

/// O dia, em São Paulo, de um instante unix.
pub fn dia_de(unix: i64) -> NaiveDate {
    Sao_Paulo.timestamp_opt(unix, 0).single().map(|t| t.date_naive()).unwrap_or_else(epoca)
}

/// A hora (com fração) em São Paulo.
pub fn hora_sp(agora: DateTime<Utc>) -> f64 {
    let t = agora.with_timezone(&Sao_Paulo);
    t.hour() as f64 + t.minute() as f64 / 60.0
}

pub fn dia(s: &str) -> Option<NaiveDate> {
    NaiveDate::parse_from_str(s, "%Y-%m-%d").ok()
}

/// Os dias lidos de `history_b64` (bit N, do menos significativo de cada byte, é `anchor_day - N`).
pub fn decodificar(b64: &str, anchor_day: i64) -> Vec<NaiveDate> {
    let bytes = base64::engine::general_purpose::STANDARD.decode(b64.trim()).unwrap_or_default();
    let ancora = epoca() + chrono::Duration::days(anchor_day);
    (0..bytes.len() * 8).filter(|&n| bytes[n >> 3] >> (n & 7) & 1 == 1).map(|n| ancora - chrono::Duration::days(n as i64)).collect()
}

/// Os dias lidos até [hoje]: o histórico dos aparelhos e os dias de sync e escolhidos (`reading_days`).
pub fn dias_lidos(resumo: &Resumo, atividade: &Atividade, hoje: NaiveDate) -> BTreeSet<NaiveDate> {
    let mut dias: BTreeSet<NaiveDate> = atividade.reading_days.iter().filter_map(|s| dia(s)).collect();
    if resumo.anchor_day > 0 {
        dias.extend(decodificar(&resumo.history_b64, resumo.anchor_day));
    }
    dias.retain(|d| *d <= hoje);
    dias
}

/// A sequência atual (conta hoje só se lido; senão termina ontem) e a maior.
pub fn sequencias(dias: &BTreeSet<NaiveDate>, hoje: NaiveDate) -> (u32, u32) {
    let um = chrono::Duration::days(1);
    let mut d = if dias.contains(&hoje) { hoje } else { hoje - um };
    let mut atual = 0;
    while dias.contains(&d) {
        atual += 1;
        d -= um;
    }
    let (mut maior, mut corrida, mut antes): (u32, u32, Option<NaiveDate>) = (0, 0, None);
    for &d in dias.iter().filter(|d| **d <= hoje) {
        corrida = if antes.is_some_and(|a| d - a == um) { corrida + 1 } else { 1 };
        maior = maior.max(corrida);
        antes = Some(d);
    }
    (atual, maior)
}

/// Uma duração como o painel (`duration`): minutos arredondados.
pub fn duracao(segundos: f64) -> String {
    let minutos = (segundos / 60.0).round() as i64;
    let (h, m) = (minutos / 60, minutos % 60);
    match (h, m) {
        (0, m) => format!("{m} min"),
        (h, 0) => format!("{h} h"),
        (h, m) => format!("{h} h {m} min"),
    }
}

/// A saudação pela hora (`greeting`).
pub fn saudacao(hora: f64) -> &'static str {
    // As faixas do Início do app, para as duas telas falarem igual.
    if (5.0..12.0).contains(&hora) {
        "Bom dia"
    } else if (12.0..18.0).contains(&hora) {
        "Boa tarde"
    } else {
        "Boa noite"
    }
}

const MESES: [&str; 12] = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"];

pub fn mes_curto(m: u32) -> &'static str {
    MESES[(m as usize).saturating_sub(1) % 12]
}

/// "21 dez", com o ano quando não é o de [hoje].
pub fn data_curta(d: NaiveDate, hoje: NaiveDate) -> String {
    let base = format!("{} {}", d.day(), mes_curto(d.month()));
    if d.year() == hoje.year() { base } else { format!("{base} {}", d.year()) }
}

/// "21 dez 2026".
pub fn data_longa(d: NaiveDate) -> String {
    format!("{} {} {}", d.day(), mes_curto(d.month()), d.year())
}

/// Há quanto tempo (`ago`): minutos, horas, dias; depois de 30 dias, a data.
pub fn ha_quanto(unix: i64, agora: i64) -> String {
    let s = (agora - unix) as f64;
    if s < 3600.0 {
        format!("há {} min", ((s / 60.0).round() as i64).max(1))
    } else if s < 86400.0 {
        format!("há {} h", (s / 3600.0).round() as i64)
    } else if s < 86400.0 * 30.0 {
        let n = (s / 86400.0).round() as i64;
        format!("há {n} {}", if n == 1 { "dia" } else { "dias" })
    } else {
        data_longa(dia_de(unix))
    }
}

/// O mesmo item o dia todo, outro amanhã (`ofTheDay`).
pub fn indice_do_dia(n: usize, hoje: NaiveDate) -> usize {
    let semente = hoje.year() as u64 * 400 + hoje.month0() as u64 * 31 + hoje.day() as u64;
    ((semente * 2654435761) % n.max(1) as u64) as usize
}

/// A segunda-feira da semana de [d].
pub fn segunda_de(d: NaiveDate) -> NaiveDate {
    d - chrono::Duration::days(d.weekday().num_days_from_monday() as i64)
}

/// Os tons 1-4 de um dia lido, pela mediana dos últimos 90 dias misturada a um padrão (`shadeLevels`).
pub struct Niveis {
    base: f64,
}

impl Niveis {
    pub fn de(entradas: &[(NaiveDate, f64)], padrao: f64, hoje: NaiveDate) -> Niveis {
        let corte = hoje - chrono::Duration::days(90);
        let mut v: Vec<f64> = entradas.iter().filter(|(d, x)| *d > corte && *x > 0.0).map(|(_, x)| *x).collect();
        v.sort_by(|a, b| a.total_cmp(b));
        let n = v.len();
        let mediana = match n {
            0 => 0.0,
            n if n % 2 == 1 => v[(n - 1) / 2],
            n => (v[n / 2 - 1] + v[n / 2]) / 2.0,
        };
        let anterior = 14.0;
        Niveis { base: (anterior * padrao + n as f64 * mediana) / (anterior + n as f64) }
    }

    pub fn nivel(&self, quanto: Option<f64>) -> i32 {
        let Some(q) = quanto else { return 2 };
        let r = q / self.base;
        if r < 0.5 {
            1
        } else if r < 1.25 {
            2
        } else if r < 2.0 {
            3
        } else {
            4
        }
    }
}

/// Os humores de ritmo ("fast-paced") ficam à parte.
pub fn e_ritmo(humor: &str) -> bool {
    humor.to_lowercase().ends_with("-paced")
}

/// O emoji de cada humor do Hardcover (`moods.js`).
pub fn emoji_humor(humor: &str) -> &'static str {
    match humor.to_lowercase().as_str() {
        "adventurous" => "🗺️",
        "challenging" => "🧗",
        "dark" => "🌑",
        "emotional" => "🥹",
        "funny" => "😂",
        "hopeful" => "🌅",
        "informative" => "💡",
        "inspiring" => "✨",
        "lighthearted" => "🎈",
        "mysterious" => "🔍",
        "reflective" => "🪞",
        "relaxing" => "🛋️",
        "sad" => "😢",
        "tense" => "😬",
        "romantic" => "💕",
        "cozy" => "☕",
        "scary" => "👻",
        "fast-paced" => "⚡",
        "medium-paced" => "🚶",
        "slow-paced" => "🐢",
        _ => "📖",
    }
}

/// Quantos livros têm cada etiqueta, mais comuns primeiro (`tagCounts`).
pub fn contar<'a>(etiquetas: impl Iterator<Item = &'a Vec<String>>) -> Vec<(String, i64)> {
    let mut contagem: std::collections::HashMap<String, i64> = std::collections::HashMap::new();
    for lista in etiquetas {
        for t in lista {
            *contagem.entry(t.clone()).or_default() += 1;
        }
    }
    let mut v: Vec<(String, i64)> = contagem.into_iter().collect();
    v.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    v
}

pub fn pct(p: f64) -> String {
    format!("{}%", (p * 100.0).round() as i64)
}

/// Números com ponto de milhar.
pub fn milhar(n: i64) -> String {
    let s = n.abs().to_string();
    let mut out = String::new();
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i) % 3 == 0 {
            out.push('.');
        }
        out.push(c);
    }
    if n < 0 { format!("-{out}") } else { out }
}

#[cfg(test)]
mod testes {
    use super::*;
    use base64::Engine;
    use serde_json::json;

    fn d(s: &str) -> NaiveDate {
        NaiveDate::parse_from_str(s, "%Y-%m-%d").unwrap()
    }

    fn b64(bits: &[usize], bytes: usize) -> String {
        let mut v = vec![0u8; bytes];
        for &b in bits {
            v[b >> 3] |= 1 << (b & 7);
        }
        base64::engine::general_purpose::STANDARD.encode(v)
    }

    #[test]
    fn historico_decodifica_bits_e_junta_reading_days() {
        // anchor 9851 = 2026-12-21 (dias desde 2000-01-01); bits 0, 1 e 3.
        let resumo: Resumo = serde_json::from_value(json!({"anchor_day": 9851, "history_b64": b64(&[0, 1, 3], 4), "devices": []})).unwrap();
        let atividade: Atividade = serde_json::from_value(json!({"reading_days": ["2026-12-10", "2026-12-25"]})).unwrap();
        let dias = dias_lidos(&resumo, &atividade, d("2026-12-21"));
        assert_eq!(dias.into_iter().collect::<Vec<_>>(), [d("2026-12-10"), d("2026-12-18"), d("2026-12-20"), d("2026-12-21")]);
    }

    #[test]
    fn sem_historico_do_aparelho_vale_so_reading_days() {
        let resumo: Resumo = serde_json::from_value(json!({"anchor_day": 0, "history_b64": "AAAA"})).unwrap();
        let atividade: Atividade = serde_json::from_value(json!({"reading_days": ["2026-12-20"]})).unwrap();
        assert_eq!(dias_lidos(&resumo, &atividade, d("2026-12-21")).len(), 1);
    }

    #[test]
    fn sequencia_conta_hoje_so_se_lido() {
        let mut dias: BTreeSet<NaiveDate> = [d("2026-12-01"), d("2026-12-02"), d("2026-12-03"), d("2026-12-04"), d("2026-12-19"), d("2026-12-20")].into();
        assert_eq!(sequencias(&dias, d("2026-12-21")), (2, 4));
        dias.insert(d("2026-12-21"));
        assert_eq!(sequencias(&dias, d("2026-12-21")), (3, 4));
        assert_eq!(sequencias(&dias, d("2026-12-23")), (0, 4));
    }

    #[test]
    fn hoje_e_o_dia_de_sao_paulo() {
        let agora = DateTime::parse_from_rfc3339("2026-12-22T02:30:00Z").unwrap().with_timezone(&Utc);
        assert_eq!(hoje_sp(agora), d("2026-12-21"));
        assert_eq!(dia_de(1797906600), d("2026-12-21")); // 2026-12-22T02:30Z
    }

    #[test]
    fn duracao_como_o_painel() {
        assert_eq!(duracao(0.0), "0 min");
        assert_eq!(duracao(35.0 * 60.0), "35 min");
        assert_eq!(duracao(2.0 * 3600.0), "2 h");
        assert_eq!(duracao(2.0 * 3600.0 + 10.0 * 60.0 + 20.0), "2 h 10 min");
    }

    #[test]
    fn com_sessoes_soma_o_tempo_do_x3_sem_contar_em_dobro() {
        // 2026-12-20 é domingo; 2026-12-21, segunda. O Kindle mediu 859 s no dia 20 e 31 s no 21.
        let resumo = json!({"seconds": 12607.0, "dow": [100, 0, 0, 0, 0, 0, 859], "devices": [{"device": "Kindle"}],
            "daily": [{"date": "2026-12-20", "seconds": 859.0}, {"date": "2026-12-21", "seconds": 31.0}]});
        // Os livros: no dia 20 o X3 (3501 s) e o Kindle (52 s) em livros diferentes; no 21 só o X3.
        let livros = json!({"books": [
            {"document": "a", "days": [{"day": "2026-12-20", "seconds": 3501}, {"day": "2026-12-21", "seconds": 2922}]},
            {"document": "b", "days": [{"day": "2026-12-20", "seconds": 52}, {"day": "2026-12-19", "seconds": 10}]},
        ]});
        let v = com_sessoes(&resumo, &[livros]);
        let r: Resumo = serde_json::from_value(v.clone()).unwrap();
        let dia = |d: &str| r.daily.iter().find(|x| x.date == d).map(|x| x.seconds);
        assert_eq!(dia("2026-12-20"), Some(3553.0), "o maior entre o resumo e a soma dos livros");
        assert_eq!(dia("2026-12-21"), Some(2922.0));
        assert_eq!(dia("2026-12-19"), Some(10.0), "dia que o resumo não tinha entra");
        let extra = (3553.0 - 859.0) + (2922.0 - 31.0) + 10.0;
        assert_eq!(r.seconds, 12607.0 + extra);
        assert_eq!(r.dow[6], 859.0 + (3553.0 - 859.0), "domingo");
        assert_eq!(r.dow[0], 100.0 + (2922.0 - 31.0), "segunda");
        assert_eq!(r.dow[5], 10.0, "sábado");
        assert_eq!(r.daily.windows(2).all(|w| w[0].date < w[1].date), true, "em ordem");
        assert_eq!(v["devices"], resumo["devices"], "o resto fica");
    }

    #[test]
    fn com_sessoes_mostra_tempo_de_quem_so_tem_o_x3() {
        let resumo = json!({"seconds": 0, "dow": [], "daily": [], "devices": []});
        let livros = json!({"books": [{"document": "a", "days": [{"day": "2026-12-21", "seconds": 600}]}]});
        let r: Resumo = serde_json::from_value(com_sessoes(&resumo, &[livros])).unwrap();
        assert!(r.tem_tempo(), "10 min do X3 contam como tempo medido");
        assert_eq!(r.dow.len(), 7);
    }

    #[test]
    fn saudacao_por_hora() {
        // As mesmas faixas do Início do app.
        assert_eq!(saudacao(4.9), "Boa noite");
        assert_eq!(saudacao(5.0), "Bom dia");
        assert_eq!(saudacao(12.0), "Boa tarde");
        assert_eq!(saudacao(17.99), "Boa tarde");
        assert_eq!(saudacao(18.0), "Boa noite");
        assert_eq!(saudacao(22.5), "Boa noite");
    }

    #[test]
    fn ha_quanto_em_portugues() {
        let agora = 1_800_000_000;
        assert_eq!(ha_quanto(agora - 30, agora), "há 1 min");
        assert_eq!(ha_quanto(agora - 3 * 3600, agora), "há 3 h");
        assert_eq!(ha_quanto(agora - 2 * 86400, agora), "há 2 dias");
        assert_eq!(ha_quanto(agora - 86400, agora), "há 1 dia");
    }

    #[test]
    fn grifo_do_dia_estavel_no_dia() {
        let i = indice_do_dia(7, d("2026-12-21"));
        assert!(i < 7);
        assert_eq!(i, indice_do_dia(7, d("2026-12-21")));
        // seed = 2026*400 + 11*31 + 21 = 810762; (810762 * 2654435761) % 7
        assert_eq!(i, ((810762u64 * 2654435761) % 7) as usize);
    }

    #[test]
    fn niveis_pela_mediana_dos_ultimos_90_dias() {
        // Sem histórico vale o padrão: 20 páginas.
        let n = Niveis::de(&[], 20.0, d("2026-12-21"));
        assert_eq!([n.nivel(Some(5.0)), n.nivel(Some(20.0)), n.nivel(Some(30.0)), n.nivel(Some(50.0)), n.nivel(None)], [1, 2, 3, 4, 2]);
    }

    #[test]
    fn segunda_da_semana() {
        assert_eq!(segunda_de(d("2026-12-21")), d("2026-12-21"));
        assert_eq!(segunda_de(d("2026-12-27")), d("2026-12-21"));
    }
}
