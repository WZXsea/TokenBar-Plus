//! The panel only receives display fields. The raw ledger and account session stay in the host.
use serde::Serialize;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreditGroup {
    pub name: String,
    pub remaining: f64,
    pub expires_at_ms: Option<i64>,
    pub date_label: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Credits {
    pub remaining: f64,
    pub groups: Vec<CreditGroup>,
    pub sampled_at_ms: i64,
    pub ledger_as_of_ms: Option<i64>,
    pub account_scope: String,
    pub days: Vec<tokenbar_helper::credits::Day>,
    pub plan_type: Option<String>,
}
