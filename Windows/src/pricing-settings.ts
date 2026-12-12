import { invoke } from "@tauri-apps/api/core";
import { el } from "./dom";
import { platformList, platformNames, type PriceRates, type PriceRule, type PriceTier, type Snapshot } from "./model";

const rateFields = [
  ["inputPerMillion", "输入"],
  ["cachedInputPerMillion", "缓存读取"],
  ["cacheWritePerMillion", "缓存写入"],
  ["outputPerMillion", "输出与推理"],
] as const;
const tierLabels: Record<PriceTier, string> = { any: "所有档位", standard: "标准", fast: "快速" };
type QuoteRates = { [K in keyof PriceRates]: number | null };

export function pricingEditor(initial: PriceRule[], observed: NonNullable<Snapshot["pricingModels"]>) {
  let rules = initial.map(rule => ({ ...rule }));
  let editing: PriceRule | null | undefined;
  let quoteGeneration = 0;

  const list = el("div", "pricing-list");
  const editor = el("div", "pricing-editor");
  const platform = el("select");
  for (const value of platformList) {
    if (value === "workbuddy") continue;
    const option = el("option", "", platformNames[value]);
    option.value = value;
    platform.append(option);
  }
  const model = el("input");
  model.placeholder = "输入或选择模型 ID";
  model.setAttribute("list", "pricing-models");
  model.spellcheck = false;
  const suggestions = el("datalist");
  suggestions.id = "pricing-models";
  const tier = el("select");
  for (const [value, label] of Object.entries(tierLabels)) {
    const option = el("option", "", label);
    option.value = value;
    tier.append(option);
  }
  const rateInputs = rateFields.map(([key, label]) => {
    const input = el("input");
    input.type = "number";
    input.min = "0";
    input.max = "1000000";
    input.step = "any";
    input.inputMode = "decimal";
    return { key, label, input };
  });
  const quoteInfo = el("p", "muted small");
  quoteInfo.setAttribute("role", "status");
  const status = el("p", "notice");
  status.setAttribute("role", "status");

  function control(label: string, action: () => void, className = "") {
    const button = el("button", className, label);
    button.type = "button";
    button.addEventListener("click", action);
    return button;
  }
  function field(label: string, input: HTMLElement) {
    const field = el("label", "field");
    field.append(el("span", "", label), input);
    return field;
  }
  function updateSuggestions() {
    const models = [...new Set(observed.filter(item => item.platform === platform.value).map(item => item.modelID))].sort();
    suggestions.replaceChildren(...models.map(model => {
      const option = el("option");
      option.value = model;
      return option;
    }));
  }
  function clearQuote() {
    quoteGeneration++;
    quoteInfo.textContent = "";
    applyQuote.hidden = true;
    quote.disabled = false;
  }
  let availableQuote: QuoteRates | null = null;
  const quote = control("查询自动报价", () => {
    const name = model.value.trim();
    if (!name) {
      status.textContent = "请先填写模型 ID。";
      model.focus();
      return;
    }
    clearQuote();
    status.textContent = "";
    const generation = quoteGeneration;
    quote.disabled = true;
    quoteInfo.textContent = "正在查询自动报价…";
    const serviceTier = tier.value === "fast" ? "fast" : "standard";
    void invoke<{ rates: QuoteRates | null }>("price_quote", { platform: platform.value, modelId: name, serviceTier })
      .then(({ rates }) => {
        if (generation !== quoteGeneration) return;
        availableQuote = rates;
        const known = rateFields.filter(([key]) => rates?.[key] != null);
        quoteInfo.textContent = !known.length ? "该模型暂无自动报价。" : (serviceTier === "fast" ? "快速" : "标准")
          + "档报价 · " + known.map(([key, label]) => label + " $" + rates![key]).join(" · ");
        applyQuote.hidden = !known.length;
      }).catch(error => {
        if (generation === quoteGeneration) quoteInfo.textContent = "无法获取自动报价：" + String(error);
      }).finally(() => {
        if (generation === quoteGeneration) quote.disabled = false;
      });
  }, "small");
  const applyQuote = control("填入已知单价", () => {
    for (const { key, input } of rateInputs) {
      const value = availableQuote?.[key];
      if (value != null) input.value = String(value);
    }
    status.textContent = "";
  }, "small");
  platform.addEventListener("change", () => { updateSuggestions(); clearQuote(); });
  tier.addEventListener("change", clearQuote);
  model.addEventListener("input", clearQuote);
  const fields = el("div", "pricing-fields");
  fields.append(...rateInputs.map(({ label, input }) => field(label, input)));
  const actions = el("div", "detail-actions");
  const save = control("应用规则", () => {
    if (editing === undefined) return;
    const modelID = model.value.trim();
    if (!modelID || [...modelID].length > 200 || /[\p{Cc}\p{Cf}]/u.test(modelID)) {
      status.textContent = "模型 ID 须为 1–200 个可显示字符。";
      model.focus();
      return;
    }
    const serviceTier = tier.value as PriceTier;
    const provider = platform.value as PriceRule["platform"];
    const duplicate = rules.some(rule => rule.id !== editing?.id && rule.platform === provider
      && rule.modelID.trim().toLowerCase() === modelID.toLowerCase() && (rule.serviceTier ?? "any") === serviceTier);
    if (duplicate) {
      status.textContent = "此平台、模型与档位的规则已存在。";
      return;
    }
    const rates = {} as PriceRates;
    for (const { key, label, input } of rateInputs) {
      const value = input.valueAsNumber;
      if (!Number.isFinite(value) || value < 0 || value > 1_000_000) {
        status.textContent = label + "单价须在 0 到 1,000,000 美元之间。";
        input.focus();
        return;
      }
      rates[key] = value;
    }
    const entry: PriceRule = {
      id: editing?.id ?? crypto.randomUUID(), platform: provider, modelID, serviceTier, enabled: editing?.enabled ?? true, ...rates,
    };
    rules = editing ? rules.map(rule => rule.id === entry.id ? entry : rule) : [...rules, entry];
    closeEditor();
    renderList();
  }, "small");
  actions.append(save, control("取消", () => { closeEditor(); add.focus(); }, "small"));
  const quoteControls = el("div", "detail-actions");
  quoteControls.append(quote, applyQuote);
  editor.append(field("平台", platform), field("模型 ID", model), suggestions, field("服务档位", tier),
    el("p", "muted small", "每百万 Token 的美元单价"), fields, quoteControls, quoteInfo, status, actions);
  const add = control("添加价格规则", () => openEditor(null), "small");
  const content = el("div", "pricing-content");
  content.append(el("p", "muted small", "已启用的规则用于费用估算，平台上报的费用继续采用原始记录。"),
    list, add, editor);
  function renderList() {
    list.replaceChildren();
    if (!rules.length) list.append(el("p", "muted small", "暂无价格规则。"));
    for (const rule of rules) {
      const row = el("div", "pricing-rule");
      const enabled = rule.enabled ?? true;
      const label = el("p", "", rule.modelID);
      const summary = el("p", "muted small", platformNames[rule.platform] + " · " + tierLabels[rule.serviceTier ?? "any"] + (enabled ? "" : " · 已停用"));
      const commands = el("div", "detail-actions");
      const edit = control("编辑", () => openEditor(rule), "small");
      const toggle = control(enabled ? "停用" : "启用", () => {
        rule.enabled = !enabled;
        renderList();
      }, "small");
      const remove = control("删除", () => { rules = rules.filter(entry => entry.id !== rule.id); renderList(); }, "small");
      for (const element of [edit, toggle, remove]) element.setAttribute("aria-label", element.textContent + " " + rule.modelID);
      commands.append(edit, toggle, remove);
      row.append(label, summary, commands);
      list.append(row);
    }
  }
  function openEditor(rule: PriceRule | null) {
    editing = rule;
    platform.value = rule?.platform ?? "codex";
    model.value = rule?.modelID ?? "";
    tier.value = rule?.serviceTier ?? "any";
    for (const { key, input } of rateInputs) input.value = rule?.[key] == null ? "" : String(rule[key]);
    clearQuote();
    updateSuggestions();
    status.textContent = "";
    editor.hidden = false;
    list.hidden = true;
    add.hidden = true;
    model.focus();
  }
  function closeEditor() {
    editing = undefined;
    clearQuote();
    editor.hidden = true;
    list.hidden = false;
    add.hidden = false;
  }
  closeEditor();
  renderList();
  return {
    content,
    collect() {
      if (editing !== undefined) {
        status.textContent = "请先应用或取消正在编辑的价格规则。";
        model.focus();
        return null;
      }
      return rules;
    },
  };
}
