const board = document.querySelector("main");
const choices = (items, active) => items.map(item =>
  item === active ? `<b>${item}</b>` : `<span>${item}</span>`).join("");
const explanation = "Shaded: where the weight may be today. An estimate, not a weighing.";

// Synthetic layout samples: day offset, date, measurement and ordinal.
const weight = {
  field:"Weight", unit:"kg", period:"All time", range:"Jul 4 – Today", days:140,
  dates:[[0,"Jul 4"],[28,"Aug"],[59,"Sep"],[89,"Oct"],[120,"Nov"],[140,"Today"]],
  low:1, high:11, curve:[.77,.45,.46],
  rows:[[0,"Jul 4",3.2,"48th"],[28,"Aug 1",3.9,"44th"],[59,"Sep 1",4.5,"41st"],
    [89,"Oct 1",5.1,"43rd"],[114,"Oct 26",5.392,"40th"],[125,"Nov 6",5.7,"42nd"]]
};
const month = {
  ...weight, period:"Month", range:"November", days:29, low:4, high:8,
  dates:[[0,"1"],[7,"8"],[14,"15"],[20,"Today"],[28,"29"]], curve:[.56,.46,.40],
  rows:[[0,"Nov 1",5.56,"41st"],[5,"Nov 6",5.7,"42nd"]]
};
const lengthSample = {
  ...month, field:"Length", unit:"cm", range:"October", days:30, low:50, high:66,
  dates:[[0,"1"],[7,"8"],[14,"15"],[21,"22"],[28,"29"]], curve:[.67,.5,.41],
  rows:[[0,"Oct 1",55,"39th"],[10,"Oct 11",56,"38th"],[21,"Oct 22",57.5,"44th"],[30,"Oct 31",58,"41st"]]
};
const pounds = {
  ...weight, unit:"lb", period:"Week", range:"Oct 26 – Nov 1", days:6,
  dates:["M","T","W","Th","F","Sa","Su"].map((name, day) => [day,name]),
  low:8.5, high:16.5, curve:[.56,.50,.46],
  rows:[[0,"Oct 26",11.875,"40th"],[3,"Oct 29",12.0625,"41st"],[6,"Nov 1",12.25,"42nd"]]
};
const early = {
  ...pounds, unit:"kg", low:2, high:5, range:"Jul 6 – 12", curve:[.56,.54,.53],
  rows:[[0,"Jul 6",3.2,"45th"],[3,"Jul 9",3.14,"37th"]]
};
const currentWeek = {
  ...pounds, rows:pounds.rows.slice(0,2),
  dates:[...pounds.dates.slice(0,6),[6,"Today"]]
};
const single = {
  ...lengthSample, field:"Head size", unit:"in", low:14, high:17, rows:[[21,"Oct 22",15]]
};
const display = (n, unit) => unit === "lb"
  ? `${Math.floor(n)} lb ${16 * (n % 1)} oz` : `${Number(n.toFixed(2))} ${unit}`;

function chart(data, options, reading, who) {
  const {unit, low, high, days, dates, rows, curve} = data;
  const {compact, ax, band, selected} = options;
  const width = compact ? 375 : 402;
  const height = ax ? (band ? 402 : 316) : compact ? (band ? 218 : 164) : 270;
  const inset = days === 6 ? width / 14 : 12;
  const x = day => inset + (width - 2 * inset) * day / days;
  const y = value => height * (high - value) / (high - low);
  const label = (left, top, text, style = "") =>
    `<span class="${style}" style="left:${left}px;top:${top}px">${text}</span>`;
  const scale = [high, (low + high) / 2, low].map(n =>
    `<span class="scale" style="top:${y(n)}px">${display(n, unit)}</span>`).join("");
  const ticks = (ax ? [dates[0], dates.at(-1)] : dates).map(([day, text]) =>
    label(Math.max(ax ? 55 : 27, Math.min(width - (ax ? 55 : 27), x(day))), height + (ax ? 28 : 16), text)).join("");
  let lines = "", ranks = "";
  if (who) {
    const [a,b,c] = curve;
    ["75th","50th","25th"].forEach((name, i) => {
      const shift = [days === 6 || days === 29 ? -.17 : -.11, 0, .14][i];
      const spread = days === 140 && i === 2 ? .09 : 0;
      const level = (v, t) => height * (v + shift + spread*t);
      const t = [ax ? .49 : .8, days === 140 ? .34 : .89, days === 6 ? .73 : .77][i];
      lines += `<path d="M${x(0)} ${level(a,0)} Q${width/2} ${level(b,.5)} ${x(days)} ${level(c,1)}"/>`;
      ranks += label(x(days*t), level((1-t)**2*a + 2*t*(1-t)*b + t*t*c,t), name, "rank");
    });
  }
  let shade = "";
  if (band) {
    const [day,,last] = rows.at(-1);
    const end = x(band.today);
    const top = y(band.center * 1.05), bottom = y(band.center * .95);
    shade = `<path class="band" d="M${x(day)} ${y(last)} L${end} ${top} V${bottom} Z"/>`;
  }
  const points = rows.map(([day,,n]) => `${x(day)},${y(n)}`).join(" ");
  return `<div class="plot" style="height:${height}px">
    <svg width="${width}" height="${height}">
      <path class="grid" d="M0 0H${width} M0 ${height/2}H${width} M0 ${height}H${width}"/>
      ${shade}${lines}
      ${selected ? `<rect x="${x(3)-inset+3}" y="96" width="${2*inset-6}" height="${height-122}" rx="10"/>` : ""}
      <polyline points="${points}"/>
      ${rows.map(([day,,n]) => `<circle cx="${x(day)}" cy="${y(n)}" r="5"/>`).join("")}
    </svg>
    ${scale}${ticks}${ranks}<div class="reading">${reading}</div>
    ${who ? `<div class="source">WHO growth standards</div>` : ""}
  </div>`;
}

function screen(data, options = {}) {
  const {field, unit, period, range, rows} = data;
  const {missing, gain, band, selected, compact, ax, continuation, empty} = options;
  const who = !missing;
  const entries = selected ? [rows[1]] : rows.slice().reverse();
  const [,,n,rank] = entries[0];
  const value = `<strong>${display(n, unit)}</strong>${who ? `<small>${rank} percentile</small>` : ""}
    ${gain ? `<small>${gain}</small>` : ""}`;
  const hint = missing && missing !== "hidden" ?
    `<aside><span>Set ${missing} to see growth percentiles.</span><i>›</i><b>×</b></aside>` : "";
  const list = entries.map(([,stamp,amount,ordinal]) =>
    `<article><time>${stamp}</time>${field} ${display(amount, unit)}${who ? `<small>${ordinal} percentile</small>` : ""}<i>›</i></article>`).join("");
  const content = empty ? `<div class="empty"><strong>No measurements</strong>Tap + to add the first measurement.</div>` :
    `${chart(data, options, value, who)}
     ${band ? `<div class="note">${explanation}</div>` : ""}${hint}
     ${selected ? `<footer>Thursday<i>All days</i></footer>` : ""}${list}`;
  return `<section class="phone ${compact ? "compact" : ""} ${ax ? "ax" : ""} ${continuation ? "continuation" : ""}">
    <div class="real-full"></div><div class="real-tabs"></div>
    <div class="content">
      <nav>${choices(["Feeding","Diapers","Pumping","Growth"],"Growth")}</nav>
      <header><strong>${period === "All time" ? range : `<i>‹</i>${range}<i>›</i>`}</strong>
        <div>${choices(["Week","Month","All time"],period)}</div></header>
      <div class="picker">${choices(["Weight","Length","Head size"],field)}</div>
      ${content}
    </div>
  </section>`;
}

const gain = "+28 g a day since Oct 26";
const estimate = {gain, band:{today:140, center:5.95}};
board.innerHTML = (board.classList.contains("preview") ? [
  screen(weight, estimate),
  screen(month, {gain:"+28 g a day since Nov 1", band:{today:20, center:5.95}}),
  screen(pounds, {selected:true, gain:"+1 oz a day since Oct 26"}),
  screen(early, {gain:"−20 g a day since Jul 6"}),
  screen(weight, {gain, missing:"birth date and sex"}),
  screen(weight, {compact:true, ...estimate}),
  screen(weight, {ax:true, ...estimate}),
  screen(weight, {ax:true, continuation:true, ...estimate}),
  screen(currentWeek, {gain:"+1 oz a day since Oct 26", band:{today:6, center:12.2}})
] : [
  screen(weight), screen(lengthSample), screen(pounds, {selected:true}),
  screen(weight, {missing:"birth date and sex"}), screen(lengthSample, {missing:"birth date"}),
  screen(single, {missing:"sex"}), screen(pounds, {compact:true}),
  screen(weight, {ax:true, missing:"hidden"}), screen(month, {empty:true})
]).join("");
