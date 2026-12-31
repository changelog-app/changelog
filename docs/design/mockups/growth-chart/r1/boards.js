const board = document.querySelector("main");
const layout = board.className;
const week = ["M", "T", "W", "Th", "F", "Sa", "Su"];
const fields = ["Weight", "Length", "Head size"];
const categories = ["Feeding", "Diapers", "Pumping", "Growth"];
const choices = (items, active) => items.map(item =>
  item === active ? `<b>${item}</b>` : `<span>${item}</span>`).join("");

function phone(category, period, range, content, size = "") {
  const periods = category === "Growth" ? ["Week", "Month", "All time"] : ["Week", "Month"];
  const date = period === "All time" ? range : `<i>‹</i>${range}<i>›</i>`;
  return `<section class="phone ${size}">
    <div class="real-full"></div><div class="real-tabs"></div>
    <div class="content">
      <nav>${choices(categories, category)}</nav>
      <header><strong>${date}</strong><div>${choices(periods, period)}</div></header>
      ${content}
    </div>
  </section>`;
}

// Day offset, display value in the axis unit, date, synthetic rank.
const weight = {
  field: "Weight", period: "All time", range: "Aug 6 – Today", days: 92,
  ticks: ["Aug 6", "Sep", "Oct", "Today"], unit: "kg", low: 2, high: 7,
  readings: [[0, 3.2, "Aug 6", "48th"], [14, 3.8, "Aug 20", "49th"],
    [31, 4.4, "Sep 6", "45th"], [49, 4.8, "Sep 24", "41st"],
    [61, 5.2, "Oct 6", "44th"], [81, 5.5, "Oct 26", "40th"], [92, 5.7, "Nov 6", "42nd"]]
};
const length = {
  field: "Length", period: "Month", range: "October", days: 30,
  ticks: ["1", "8", "15", "22", "29"], unit: "cm", low: 52, high: 62,
  readings: [[0, 55, "Oct 1", "39th"], [10, 56, "Oct 11", "38th"],
    [21, 57.5, "Oct 22", "44th"], [30, 58, "Oct 31", "41st"]]
};
const pounds = {
  field: "Weight", period: "Week", range: "Nov 2 – 8", days: 6, ticks: week,
  unit: "lb", low: 10.5, high: 14.5,
  readings: [[0, 12.25, "Nov 2", "40th"], [2, 12.5, "Nov 4", "42nd"], [4, 12.625, "Nov 6", "43rd"]]
};
const single = {
  field: "Head size", period: "Month", range: "October", days: 30, ticks: length.ticks,
  unit: "in", low: 14, high: 16, readings: [[21, 15, "Oct 22"]]
};

function plot(data, width, height, who, selected, large, overlay) {
  const {days, unit, readings, low, high, ticks} = data;
  const inset = days === 6 ? width / 14 : 12;
  const x = day => inset + (width - 2 * inset) * day / days;
  const y = value => height * (high - value) / (high - low);
  const points = readings.map(([day, value]) => `${x(day)},${y(value)}`).join(" ");
  const label = (left, top, text, style = "") =>
    `<span class="label ${style}" style="left:${left}px;top:${top}px">${text}</span>`;
  const scale = value => unit === "lb" ? `${Math.floor(value)} lb 8 oz` : `${value} ${unit}`;
  const bounds = label(8, 0, scale(high), "start") + label(width - 8, height, scale(low), "end");
  const mid = unit === "lb" ? label(width - 8, height / 2, "12 lb 8 oz", "end") : "";
  const curve = days === 92 ? [76, 23, 22] : days === 30 ? [68, 38, 37] : [54, 40, 35];
  const [start, control, end] = curve.map(percent => height * percent / 100);
  let lines = "", ranks = "";
  if (who) {
    ["75th", "50th", "25th"].forEach((rank, index) => {
      const offsets = days === 92 ? [-.13, 0, .17] : [-.20, 0, .26];
      const shift = offsets[index] * height;
      lines += `<path d="M${inset} ${start + shift} Q${width / 2} ${control + shift} ${width - inset} ${end + shift}"/>`;
      const t = [.84, days === 6 ? .92 : .46, days === 92 ? .24 : .64][index];
      const top = (1-t)**2 * start + 2*t*(1-t)*control + t*t*end + shift;
      ranks += label(x(t * days), top, rank, "rank");
    });
  }
  const dates = ticks.map((tick, i) => {
    const day = days === 92 ? [0, 26, 56, 92][i] : days === 30 ? i * 7 : i;
    const edge = days === 6 ? "" : i === 0 ? "start" : day === days ? "end" : "";
    return label(x(day), height + 23, tick, edge);
  }).join("");
  return `<div class="plot" style="height:${height}px">
    <svg width="${width}" height="${height}">
      <path class="grid" d="M0 0H${width} M0 ${height / 2}H${width} M0 ${height}H${width}"/>
      ${selected ? `<rect x="${x(2)-inset+3}" y="-5" width="${2*inset-6}" height="${height+10}" rx="10"/>` : ""}
      ${lines}
      <polyline points="${points}"/>
      ${readings.map(([day, value]) => `<circle cx="${x(day)}" cy="${y(value)}" r="5"/>`).join("")}
    </svg>
    ${bounds}${mid}${ranks}${large ? label(12, height + 34, ticks[0], "start") + label(width-12, height + 34, "Today", "end") : dates}${overlay}
  </div>`;
}

function growth(data, missing = "", size = "", selected = false) {
  const {field, period, range, unit, readings} = data;
  const who = !missing;
  const small = size === "compact";
  const large = size === "ax";
  const value = n => unit === "lb" ? `${Math.floor(n)} lb ${16 * (n % 1)} oz` : `${n} ${unit}`;
  const entries = selected ? [readings[1]] : readings.slice().reverse();
  const [, number, date, rank] = entries[0];
  const focus = `<div class="focus"><strong>${value(number)}</strong>${who ? `<small>${rank} percentile</small>` : ""}</div>`;
  const picker = `<div class="picker">${choices(fields, field)}</div>`;
  const source = who ? `<div class="source">WHO growth standards</div>` : "";
  const hint = missing && missing !== "hidden" ?
    `<aside><span>Set ${missing} to see growth percentiles.</span><i>›</i><b>×</b></aside>` : "";
  const day = selected ? `<footer>Wed, ${date}<i>All days</i></footer>` : "";
  const inRow = layout === "row" || small;
  const list = entries.map(([, n, stamp, ordinal], index) => {
    const first = index === 0;
    const title = first ? (inRow ? focus : `10:00 AM <small>Edit ${field.toLowerCase()}</small>`) :
      `${field} ${value(n)}${who ? `<small>${ordinal} percentile</small>` : ""}`;
    return `<article>${selected ? "" : `<time>${stamp}</time>`}${title}<i>›</i></article>`;
  }).join("");
  const height = small ? 142 : large ? 182 : layout === "lead" ? 228 : 270;
  const overlay = layout === "trace" && !large && !small ? focus : "";
  const chart = plot(data, small ? 375 : 402, height, who, selected, large, overlay);
  const headline = !inRow && (layout === "lead" || large) ? focus : "";
  return phone("Growth", period, range, `${headline}${picker}${source}${chart}${hint}${day}${list}`, size);
}

function columns(category, total, detail, kinds, amounts, max, summary, rows) {
  const bars = amounts.map(parts => `<div>${parts.map((n, i) =>
    `<span class="kind${i}" style="height:${100*n/max}%"></span>`).join("")}</div>`).join("");
  return phone(category, "Week", "Nov 2 – 8", `
    <div class="total"><strong>${total}</strong><small>${detail}</small></div>
    <div class="key">${kinds.map((kind, i) => `<span><b class="kind${i}"></b>${kind}</span>`).join("")}</div>
    <div class="bars">${bars}<span>${max}</span><span>${max/2}</span><span>0</span></div>
    <div class="days">${choices(week)}</div>
    <footer><div>Nov 2 – 8<small>${summary}</small></div></footer>
    <div class="group">Sun, Nov 8<small>${rows[0]}</small></div>
    ${rows.slice(1).map(row => `<article>${row}<i>›</i></article>`).join("")}`);
}

const screens = layout === "shared" ? [
  phone("Growth", "Month", "November", `<div class="picker">${choices(fields, "Weight")}</div>
    <p><strong>No measurements</strong>Tap + to add the first measurement.</p>`),
  columns("Feeding", "1,350 mL", "Bottle · 8 nursing sessions", ["Breast milk", "Formula"],
    [[120,60],[150,60],[90,60],[180,60],[120,60],[90,60],[180,60]], 300,
    "1,350 mL · 8 nursing sessions", ["240 mL · 1 nursing session", "4:00 PM　 Nursing, left · 8min", "1:00 PM　 Formula · 60 mL"]),
  columns("Diapers", "40 diapers", "25 wet · 11 dirty · 4 mixed", ["Wet", "Dirty", "Mixed"],
    [[3,1,1],[4,2],[3,2],[4,1,1],[4,2],[3,2,1],[4,1,1]], 8,
    "40 diapers", ["6 diapers", "8:00 PM　 Wet", "6:00 PM　 Mixed"]),
  columns("Pumping", "700 mL", "8 sessions", [],
    [[80],[120],[90],[110],[80],[100],[120]], 160,
    "700 mL · 8 sessions", ["120 mL · 1 session", "2:00 PM　 Pump · 120 mL"])
] : [
  growth(weight), growth(length), growth(pounds, "", "", true),
  growth(weight, "birth date and sex"), growth(length, "birth date"), growth(single, "sex"),
  growth(weight, "hidden", "compact"), growth(pounds, "", "compact"), growth(weight, "birth date and sex", "ax")
];
board.innerHTML = screens.join("");
