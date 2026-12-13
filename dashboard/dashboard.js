'use strict';

const stages = new Map([
  ['owner', 'Needs owner'], ['idea', 'Idea'], ['planning', 'Planning'],
  ['building', 'Building'], ['ci', 'CI'], ['merging', 'Merging'], ['shipped', 'Shipped'],
]);
const checks = ['ci-core', 'ci-ios'];
const statuses = new Map([
  ['passing', 'passing'], ['failing', 'failing'], ['pending', 'pending'],
  ['skipped', 'skipped'], ['cancelled', 'cancelled'], ['unknown', 'unknown'],
  ['not-applicable', 'n/a'],
]);
const milestoneLabels = new Map([
  ['plan', 'Plan posted'], ['decision-needed', 'Decision requested'], ['decision-made', 'Decision recorded'],
  ['assigned', 'Assigned'], ['reopened', 'Reopened'], ['parked', 'Parked'], ['halted', 'Factory halted'],
  ['ready', 'Ready for review'], ['draft', 'Returned to draft'], ['auto-merge', 'Auto-merge enabled'],
  ['merged', 'Merged'],
]);
const checkLabels = new Map([
  ['passing', 'passed'], ['failing', 'failed'], ['pending', 'pending'],
  ['skipped', 'skipped'], ['cancelled', 'cancelled'], ['unknown', 'result unknown'],
]);
const shippedLimit = 5;
const minute = 60_000;
const week = 7 * 24 * 60 * minute;
const relative = new Intl.RelativeTimeFormat(undefined, { numeric: 'always', style: 'narrow' });
const $ = (id) => document.getElementById(id);
let snapshot;
let cardSignature;
let statusSignature;

function node(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}

function utc(value) {
  return typeof value === 'string'
    && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|\+00:00)$/.test(value)
    && Number.isFinite(Date.parse(value));
}

function validMilestone(event, item) {
  return event && utc(event.at) && (event.kind === 'opened' || milestoneLabels.has(event.kind)
    || (item.kind === 'pr' && checks.includes(event.kind) && checkLabels.has(item.checks[event.kind])));
}

function validStatus(status, repository) {
  const count = (value) => Number.isSafeInteger(value) && value >= 0;
  const runPrefix = `https://github.com/${repository}/actions/runs/`;
  return status == null || ((status.last_success === null || utc(status.last_success))
    && (status.sampled == null || utc(status.sampled))
    && (status.signals === undefined || (Array.isArray(status.signals) && status.signals.every((row) =>
      Array.isArray(row) && row.length === 3 && row.every((cell) => typeof cell === 'string')
      && /^(actions(?:\/runs\/[1-9][0-9]*)?|pull\/[1-9][0-9]*|blob\/main\/docs\/OWNER-SETUP\.md)$/.test(row[2]))))
    && (status.remaining === null || count(status.remaining)) && (status.used === null || count(status.used))
    && count(status.cap) && status.cap > 0 && Array.isArray(status.rows) && status.rows.every((row) =>
    row && ['Issue', 'PR'].includes(row.kind) && Number.isSafeInteger(row.number) && row.number > 0
    && (row.head === null || (typeof row.head === 'string' && /^[a-f0-9]{40}$/.test(row.head)))
    && utc(row.since) && ['state', 'reason', 'waiting', 'action', 'retries'].every((key) => typeof row[key] === 'string')
    && (row.evidence === `https://github.com/${repository}/${row.kind === 'PR' ? 'pull' : 'issues'}/${row.number}`
      || (typeof row.evidence === 'string' && row.evidence.startsWith(runPrefix)
        && /^[1-9][0-9]{0,19}$/.test(row.evidence.slice(runPrefix.length))))));
}

function valid(data) {
  return data && typeof data.repository === 'string' && /^[a-zA-Z0-9-]+\/[a-zA-Z0-9_.-]+$/.test(data.repository)
    && !data.repository.endsWith('/.') && !data.repository.endsWith('/..')
    && validStatus(data.factoryStatus, data.repository)
    && utc(data.updatedAt) && Array.isArray(data.cards) && data.cards.every((c) =>
    c && stages.has(c.stage) && ['issue', 'pr'].includes(c.kind)
    && Number.isSafeInteger(c.number) && c.number > 0 && typeof c.title === 'string'
    && c.title.trim() && utc(c.updatedAt) && c.checks
    && checks.every((check) => statuses.has(c.checks[check]))
    && (c.closes === undefined || (Array.isArray(c.closes)
      && c.closes.every((number) => Number.isSafeInteger(number) && number > 0)))
    && (c.milestones === undefined || (Array.isArray(c.milestones)
      && c.milestones.every((event) => validMilestone(event, c)))));
}

function link(repoUrl, kind, number, text, id) {
  const anchor = node('a', '', text);
  anchor.href = `${repoUrl}/${kind === 'pr' ? 'pull' : 'issues'}/${number}`;
  anchor.id = id;
  return anchor;
}

function timestamp(at, label) {
  const time = node('time');
  time.dateTime = at;
  time.title = `${label}: ${new Date(at).toUTCString()}`;
  return time;
}

function elapsed(since, until) {
  const minutes = Math.floor((Date.parse(until) - Date.parse(since)) / minute);
  if (minutes <= 0) return '';
  if (minutes < 60) return `${minutes}m later`;
  if (minutes < 1440) return `${Math.floor(minutes / 60)}h later`;
  return `${Math.floor(minutes / 1440)}d later`;
}

function history(repoUrl, item, key, related) {
  const panel = node('div', 'history');
  const heading = node('h4', '', 'Recorded milestones');
  panel.append(heading);
  const events = item.milestones || [];
  if (events.length) {
    const list = node('ol', 'flow');
    let previous;
    for (const event of events) {
      const step = node('li', 'step');
      const state = checks.includes(event.kind) ? item.checks[event.kind] : '';
      step.dataset.result = state;
      const label = event.kind === 'opened' ? (item.kind === 'pr' ? 'Pull request opened' : 'Issue opened')
        : state ? `${event.kind} ${checkLabels.get(state)}` : milestoneLabels.get(event.kind);
      const timing = node('div', 'timing');
      timing.append(timestamp(event.at, label));
      const gap = previous && elapsed(previous, event.at);
      if (gap) timing.append(node('span', '', gap));
      step.append(node('span', 'milestone', label), timing);
      list.append(step);
      previous = event.at;
    }
    panel.append(list);
    panel.append(node('p', 'history-note', item.kind === 'pr'
      ? 'Recent activity and the latest required checks on the PR head.'
      : 'Recent factory activity on this issue.'));
  } else {
    panel.append(node('p', '', 'No dated milestones in this snapshot.'));
  }
  if (item.kind === 'pr') {
    const untimed = checks.filter((check) => !events.some((event) => event.kind === check));
    if (untimed.length) {
      panel.append(node('p', 'history-note', `Checks without a timestamp: ${
        untimed.map((check) => `${check}: ${statuses.get(item.checks[check])}`).join(', ')}.`));
    }
  }
  const links = node('div', 'history-links');
  links.append(link(repoUrl, item.kind, item.number, 'Open on GitHub', `${key}-github`));
  for (const number of related) {
    const kind = item.kind === 'pr' ? 'issue' : 'pr';
    links.append(link(repoUrl, kind, number, `${kind === 'pr' ? 'Related PR' : 'Related issue'} #${number}`,
      `${key}-related-${number}`));
  }
  panel.append(links);
  return panel;
}

function card(repoUrl, item, related) {
  const row = node('li', 'card');
  const key = `${item.kind}-${item.number}`;
  const detail = node('details', 'item');
  detail.id = key;
  const summary = node('summary', 'item-summary');
  summary.id = `${key}-summary`;
  const title = node('span', 'item-title', item.title);
  if (item.kind === 'pr' && item.stage !== 'shipped' && checks.some((check) => item.checks[check] === 'failing')) {
    title.append(' ', node('span', 'check-failure', 'CI failed'));
  }
  const merged = mergedAt(item);
  const time = timestamp(merged || item.updatedAt, merged ? 'Merged' : 'Last updated');
  time.className = 'item-age';
  time.dataset.label = merged ? 'Merged' : 'Last updated';
  summary.append(title, node('span', 'identifier', `${item.kind === 'pr' ? 'PR' : 'Issue'} #${item.number}`), time);
  detail.append(summary, history(repoUrl, item, key, related));
  row.append(detail);
  return row;
}

function updateAges() {
  for (const time of $('lanes').querySelectorAll('time')) {
    const minutes = Math.max(0, Math.floor((Date.now() - Date.parse(time.dateTime)) / minute));
    const age = minutes < 1 ? 'Just now' : minutes < 60 ? relative.format(-minutes, 'minute')
      : minutes < 1440 ? relative.format(-Math.floor(minutes / 60), 'hour')
      : relative.format(-Math.floor(minutes / 1440), 'day');
    setText(time, age);
    if (time.classList.contains('item-age')) {
      time.setAttribute('aria-label', `${time.dataset.label}: ${age}`);
      time.classList.toggle('aged', minutes >= week / minute && !time.closest('.shipped'));
    }
  }
}

function mergedAt(item) {
  return item.milestones?.find((event) => event.kind === 'merged')?.at;
}

function drawStatus(status, repoUrl) {
  const summary = status
    ? `Last successful sweep: ${status.last_success ?? 'Unknown'} · API budget remaining: ${status.remaining ?? 'Unknown'}`
      + ` · Slots used: ${status.used ?? 'Unknown'}/${status.cap} (+1 for an unblocker).`
      + (status.rows.length ? '' : ' No open items in this sweep.')
    : 'Factory status unavailable.';
  setText($('sweep-summary'), summary);
  const rows = status?.rows ?? [];
  const signals = status?.signals ?? [];
  setText($('signal-summary'), status?.sampled ? `Daily signals checked: ${status.sampled}` : '');
  const signature = JSON.stringify([repoUrl, rows, signals]);
  if (signature === statusSignature) return;
  $('signal-rows').replaceChildren(...signals.map(([kind, detail, path]) => {
    const item = node('li');
    const evidence = node('a', '', `${kind}: ${detail}`);
    evidence.href = `${repoUrl}/${path}`;
    item.append(evidence);
    return item;
  }));
  const focused = $('status-table').contains(document.activeElement) ? document.activeElement.id : '';
  const fragment = document.createDocumentFragment();
  for (const row of rows) {
    const tr = node('tr');
    const item = node('th');
    item.scope = 'row';
    const key = `status-${row.number}`;
    item.append(link(repoUrl, row.kind.toLowerCase(), row.number, `${row.kind} #${row.number}`, key));
    const head = node('td');
    head.append(node('code', '', row.head ?? '—'));
    tr.append(item, head, ...['state', 'reason', 'since', 'waiting', 'action', 'retries'].map((k) => node('td', '', row[k])));
    const evidence = node('td');
    const anchor = node('a', '', 'View');
    anchor.href = row.evidence;
    anchor.id = `${key}-evidence`;
    anchor.setAttribute('aria-label', `View evidence for ${row.kind} #${row.number}`);
    evidence.append(anchor);
    tr.append(evidence);
    fragment.append(tr);
  }
  $('status-rows').replaceChildren(fragment);
  $('status-table').hidden = !rows.length;
  if (focused) (rows.length && $(focused) || $('status-heading')).focus({ preventScroll: true });
  statusSignature = signature;
}

function draw(data) {
  const repoUrl = `https://github.com/${data.repository}`;
  drawStatus(data.factoryStatus, repoUrl);
  $('repository-link').href = repoUrl;
  $('repository-link').hidden = false;
  setText($('repository-name'), data.repository);
  const groups = new Map([...stages.keys()].map((key) => [key, []]));
  const relatedPRs = new Map();
  for (const item of data.cards) {
    groups.get(item.stage).push(item);
    if (item.kind === 'pr') {
      for (const issue of item.closes || []) {
        if (!relatedPRs.has(issue)) relatedPRs.set(issue, []);
        relatedPRs.get(issue).push(item.number);
      }
    }
  }
  groups.get('shipped').sort((a, b) =>
    Date.parse(mergedAt(b) || b.updatedAt) - Date.parse(mergedAt(a) || a.updatedAt) || b.number - a.number);
  $('owners').textContent = groups.get('owner').length;
  $('open-prs').textContent = data.cards.filter((c) => c.kind === 'pr' && c.stage !== 'shipped').length;
  $('shipped').textContent = groups.get('shipped').length;
  const dispatches = data.humanDispatches72h;
  $('dispatches').textContent = Number.isSafeInteger(dispatches) && dispatches >= 0 ? dispatches : 'Unknown';
  $('total').hidden = false;
  $('total').textContent = `${data.cards.length} ${data.cards.length === 1 ? 'item' : 'items'}`;

  const signature = JSON.stringify([data.repository, data.cards]);
  if (signature === cardSignature) return;
  const focused = $('lanes').contains(document.activeElement) ? document.activeElement.id : '';
  const open = new Set([...$('lanes').querySelectorAll('details[open]')].map((detail) => detail.id));
  const listOf = (items) => {
    const list = node('ul', 'cards');
    for (const item of items) {
      list.append(card(repoUrl, item, item.kind === 'pr' ? item.closes || [] : relatedPRs.get(item.number) || []));
    }
    return list;
  };
  const fragment = document.createDocumentFragment();
  for (const [key, label] of stages) {
    const items = groups.get(key);
    const lane = node('section', `lane ${key}`);
    const header = node('div', 'lane-header');
    const heading = node('h3', '', label);
    heading.id = `lane-${key}`;
    lane.setAttribute('aria-labelledby', heading.id);
    header.append(heading, node('span', 'count', items.length));
    lane.append(header);
    if (items.length) {
      const limit = key === 'shipped' ? shippedLimit : items.length;
      lane.append(listOf(items.slice(0, limit)));
      if (items.length > limit) {
        const more = node('details', 'shipped-more');
        more.id = 'shipped-more';
        const summary = node('summary');
        summary.id = 'shipped-more-summary';
        summary.append(node('span', 'show-more', `Show ${items.length - limit} more shipped`),
          node('span', 'show-less', 'Show fewer shipped'));
        more.append(summary, listOf(items.slice(limit)));
        lane.append(more);
      }
    } else {
      lane.append(node('p', 'vacant', 'No items'));
    }
    fragment.append(lane);
  }
  $('lanes').replaceChildren(fragment);
  for (const id of open) {
    if ($(id)) $(id).open = true;
  }
  if (focused) {
    const target = $(focused);
    const visible = target?.getClientRects().length && !target.closest('details:not([open]) > :not(summary)');
    (visible ? target : target?.closest('.shipped-more')?.querySelector('summary') || $('board'))
      .focus({ preventScroll: true });
  }
  cardSignature = signature;
}

function setText(element, text) {
  if (element.textContent !== text) element.textContent = text;
}

function updateState(failed) {
  const age = snapshot ? Date.now() - Date.parse(snapshot.updatedAt) : 0;
  const stale = snapshot && age > 60 * minute;
  const state = failed ? 'offline' : stale ? 'stale' : 'current';
  $('state').className = `state ${state}`;
  setText($('state'), failed ? 'Refresh failed' : stale ? 'Stale' : 'Up to date');
  if (snapshot) {
    const stamp = new Date(snapshot.updatedAt);
    const text = `Updated ${stamp.toLocaleString(undefined, {
      year: 'numeric', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit',
      timeZone: 'UTC',
    })} UTC`;
    setText($('updated'), text);
  }
  let message = '';
  if (failed) message = snapshot
    ? 'Could not refresh the board. Showing the last snapshot. Retrying in a minute.'
    : 'Could not load the board. Retrying in a minute.';
  else if (stale) message = 'The last snapshot is over an hour old. Open an item on GitHub for its current status.';
  if (snapshot && !snapshot.cards.length) message += `${message ? ' ' : ''}No issues or pull requests in this snapshot.`;
  $('notice').className = message ? 'notice' : '';
  setText($('notice'), message);
  if (!snapshot) {
    setText($('sweep-summary'), 'Factory status unavailable.');
    for (const id of ['owners', 'open-prs', 'shipped']) $(id).textContent = 'N/A';
    $('dispatches').textContent = 'Unknown';
  }
}

let refreshing = false;
async function refresh() {
  if (refreshing) return;
  refreshing = true;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 20_000);
  try {
    const response = await fetch('./data.json', {
      mode: 'same-origin', credentials: 'omit', redirect: 'error', cache: 'no-store', signal: controller.signal,
    });
    if (!response.ok) throw new Error('Snapshot unavailable');
    const data = await response.json();
    if (!valid(data)) throw new Error('Invalid snapshot');
    draw(data);
    snapshot = data;
    updateState(false);
  } catch {
    updateState(true);
  } finally {
    clearTimeout(timeout);
    updateAges();
    refreshing = false;
  }
}
refresh();
setInterval(refresh, minute);
