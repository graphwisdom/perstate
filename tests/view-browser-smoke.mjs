#!/usr/bin/env node
// Playwright smoke/gate for the inert Base64 + window.__PERSTATE_VIEW__ contract.
// Default is the small security fixture. Use --mode gate (or
// PERSTATE_VIEW_SMOKE_MODE=gate) for the deterministic 2208-node CI gate.

import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import process from 'node:process';
import { promisify } from 'node:util';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { installLabelProbe, measureLabels } from './view-label-checks.mjs';

process.env.PLAYWRIGHT_BROWSERS_PATH ||= '0';
const { chromium } = await import('playwright');
const execFileAsync = promisify(execFile);
const PROJECT_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const VIEW_SCRIPT = path.join(PROJECT_ROOT, 'scripts', 'perstate-view.sh');
const VALID_MODES = new Set(['small', 'gate', 'clusters', 'all']);

function parseArguments() {
  const args = process.argv.slice(2);
  let mode = process.env.PERSTATE_VIEW_SMOKE_MODE || 'small';
  let keep = false;
  for (let index = 0; index < args.length; index++) {
    if (args[index] === '--mode') {
      if (index + 1 >= args.length) throw new Error('--mode 缺少值');
      mode = args[++index];
    } else if (args[index] === '--keep') {
      keep = true;
    } else {
      throw new Error(`未知参数: ${args[index]}`);
    }
  }
  if (!VALID_MODES.has(mode)) throw new Error(`--mode 必须是 small、gate、clusters 或 all，实际为 ${mode}`);
  return { mode, keep };
}

function writeFile(filename, content) {
  fs.mkdirSync(path.dirname(filename), { recursive: true });
  fs.writeFileSync(filename, content, 'utf8');
}

function entityDocument(id, label, type, body) {
  return `---\nid: ${id}\nlabel: ${label}\ntype: ${type}\n---\n${body}\n`;
}

function edgeDocument(from, to, type, body) {
  return `---\nfrom: ${from}\nto: ${to}\ntype: ${type}\nvalid_until: null\n---\n${body}\n`;
}

function createSmallFixture(graphDir) {
  const nodes = [
    ['alpha', 'alpha', 'Alpha', 'concept', '# Alpha\n\nALPHA SAFE TEXT'],
    ['unicode-node', 'unicode-节点', '你好，Sigma 🌏 ' + '图谱 👩‍💻 e\u0301 '.repeat(12), 'technology', '# Unicode\n\n你好，世界 🌏 · café · Καλημέρα'],
    ['proto', '__proto__', 'Prototype key', 'insight', '# Prototype\n\nPROTO CONTENT MUST REMAIN OWN DATA'],
    ['prefix', '~__proto__', 'Escaped prefix', 'insight', 'DISTINCT PREFIX CONTENT'],
    ['constructor', 'constructor', 'Constructor key', 'insight', 'CONSTRUCTOR CONTENT'],
    ['injection', 'injection', '</script><script>globalThis.__PERSTATE_INJECTED__=1</script>', 'framework', '# <img src=x onerror=globalThis.__PERSTATE_INJECTED__=2>\n\nINJECTION BODY MUST RENDER AS SAFE TEXT 你好'],
  ];
  for (const [directory, id, label, type, body] of nodes) {
    writeFile(path.join(graphDir, 'entities', directory, 'entity.md'), entityDocument(id, label, type, body));
  }

  const edges = [
    ['alpha', 'links/self.md', 'alpha', 'alpha', 'self-loop', 'SELF LOOP CONTENT', true],
    ['alpha', 'links/to-unicode-a.md', 'alpha', 'unicode-节点', 'parallel-a', 'PARALLEL EDGE A', true],
    ['alpha', 'links/to-unicode-b.md', 'alpha', 'unicode-节点', 'parallel-b', 'PARALLEL EDGE B 你好', true],
    ['injection', 'links/to-proto.md', 'injection', '__proto__', 'injection-link', '<script>globalThis.__PERSTATE_INJECTED__=3</script>', true],
    ['proto', 'links/to-alpha.md', '__proto__', 'alpha', 'prototype-link', 'PROTO EDGE CONTENT', true],
    ['constructor', 'links/to-prefix.md', 'constructor', '~__proto__', 'prefix-link', 'PREFIX EDGE CONTENT', true],
    ['alpha', 'links/dangling.md', 'alpha', 'missing-node', 'dangling', 'THIS EDGE MUST NOT ENTER THE GRAPH', false],
  ];
  for (const [directory, relativePath, from, to, type, body] of edges) {
    writeFile(path.join(graphDir, 'entities', directory, relativePath), edgeDocument(from, to, type, body));
  }
  writeFile(path.join(graphDir, 'schema', 'ontology.md'), '# Smoke ontology\n');

  return {
    name: 'small',
    nodes: nodes.map(([, id]) => id),
    legalEdges: edges.filter((edge) => edge[6]).map((edge) => `entities/${edge[0]}/${edge[1]}`),
    skippedEdges: 1,
  };
}

function createGateFixture(graphDir) {
  const nodeCount = 2208;
  const nodes = [];
  const legalEdges = [];
  const idAt = (index) => `gate-${String(index).padStart(4, '0')}`;

  for (let index = 1; index <= nodeCount; index++) {
    const id = idAt(index);
    nodes.push(id);
    writeFile(
      path.join(graphDir, 'entities', id, 'entity.md'),
      entityDocument(id, `Gate node ${String(index).padStart(4, '0')}`, index % 2 ? 'concept' : 'technology', `# Gate ${index}\n\nDeterministic node ${index} of ${nodeCount}.`),
    );
  }

  for (let index = 1; index <= nodeCount; index++) {
    const from = idAt(index);
    const to = idAt(index === nodeCount ? 1 : index + 1);
    const relativePath = 'links/to-next.md';
    writeFile(
      path.join(graphDir, 'entities', from, relativePath),
      edgeDocument(from, to, 'next', `Deterministic edge ${index}.`),
    );
    legalEdges.push(`entities/${from}/${relativePath}`);
  }

  writeFile(
    path.join(graphDir, 'entities', idAt(1), 'links/to-next-parallel.md'),
    edgeDocument(idAt(1), idAt(2), 'next-parallel', 'Parallel gate edge.'),
  );
  legalEdges.push(`entities/${idAt(1)}/links/to-next-parallel.md`);
  writeFile(
    path.join(graphDir, 'entities', idAt(1), 'links/self.md'),
    edgeDocument(idAt(1), idAt(1), 'self-loop', 'Gate self loop.'),
  );
  legalEdges.push(`entities/${idAt(1)}/links/self.md`);
  writeFile(
    path.join(graphDir, 'entities', idAt(1), 'links/dangling.md'),
    edgeDocument(idAt(1), 'gate-missing', 'dangling', 'Gate dangling edge.'),
  );
  writeFile(path.join(graphDir, 'schema', 'ontology.md'), '# Gate ontology\n');

  return { name: 'gate', nodes, legalEdges, skippedEdges: 1 };
}

function createClusterFixture(graphDir) {
  const nodes = [], legalEdges = [];
  const connect = (from, to, type = 'member') => {
    const id = `entities/${from}/links/${to}-${type}.md`;
    writeFile(path.join(graphDir, id), edgeDocument(from, to, type, 'Cluster relation.'));
    legalEdges.push(id);
  };
  // Three stars. All entities have the same type, so only connectivity can
  // account for the partition. Include parallel links, a loop and an isolate.
  for (const hub of ['east', 'north', 'west']) {
    nodes.push(hub);
    for (let i = 1; i < 64; i++) {
      const id = `${hub}-${i}`;
      nodes.push(id);
      connect(hub, id);
    }
  }
  nodes.push('alone');
  for (const id of nodes) writeFile(path.join(graphDir, 'entities', id, 'entity.md'), entityDocument(id, id, 'concept', 'Module sample.'));
  connect('east', 'north');
  connect('east', 'north', 'parallel');
  connect('north', 'west');
  connect('north', 'north', 'loop');
  return { name: 'clusters', nodes, legalEdges, skippedEdges: 0 };
}

function createBoundaryFixture(graphDir, { name, count }) {
  // Each disconnected pair forms exactly one community. The isolate must not
  // push the 128-pair case over the limit.
  const nodes = ['isolated'], legalEdges = [];
  for (let i = 0; i < count; i++) {
    const from = `left-${i}`, to = `right-${i}`;
    nodes.push(from, to);
    const edge = `entities/${from}/links/pair.md`;
    legalEdges.push(edge);
    writeFile(path.join(graphDir, edge), edgeDocument(from, to, 'pair', 'Pair.'));
  }
  for (const id of nodes) writeFile(path.join(graphDir, 'entities', id, 'entity.md'), entityDocument(id, id, 'concept', 'Node.'));
  return { name, count, nodes, legalEdges, skippedEdges: 0 };
}

async function renderFixture(root, fixture) {
  const graphDir = path.join(root, `${fixture.name}-graph`);
  const htmlPath = path.join(root, `${fixture.name}-view.html`);
  const create = { small: createSmallFixture, gate: createGateFixture, clusters: createClusterFixture };
  const expected = fixture.count ? createBoundaryFixture(graphDir, fixture) : create[fixture.name](graphDir);
  await execFileAsync('bash', [
    VIEW_SCRIPT,
    '--worktree', graphDir,
    '--session-id', `smoke-${fixture.name}`,
    '--output', htmlPath,
    ...(['small', 'gate'].includes(fixture.name) ? ['--no-clusters'] : []),
    '--no-open',
  ], {
    env: { ...process.env, HOME: root, PERSTATE_OFFLINE_ROOT: graphDir, GIT_ALLOW_PROTOCOL: 'file' },
    maxBuffer: 10 * 1024 * 1024,
  });
  return { graphDir, htmlPath, expected };
}

async function waitForReady(page, timeout) {
  await page.waitForFunction(() => Boolean(window.__PERSTATE_VIEW__?.ready), undefined, { timeout });
  const result = await page.evaluate(async () => {
    try {
      await window.__PERSTATE_VIEW__.ready;
      return { ok: true };
    } catch (error) {
      return {
        ok: false,
        name: error?.name,
        message: error?.message || String(error),
        stage: error?.stage,
        stack: error?.stack,
        cause: error?.cause?.stack || error?.cause?.message || String(error?.cause || ''),
      };
    }
  });
  if (!result.ok) {
    throw new Error(`${result.name || 'ViewError'} [${result.stage || 'unknown'}]: ${result.message}\n${result.cause || result.stack || ''}`);
  }
}

async function graphSnapshot(page) {
  return page.evaluate(() => {
    const view = window.__PERSTATE_VIEW__;
    // Independently check the rendered dots, not the layout's collision model.
    const points = view.graph.mapNodes((key) => {
      const data = view.renderer.getNodeDisplayData(key);
      return { ...view.renderer.framedGraphToViewport(data), radius: view.renderer.scaleSize(data.size) };
    }).sort((a, b) => a.x - b.x);
    let overlaps = 0;
    const diameter = 2 * Math.max(...points.map((p) => p.radius));
    for (const [i, a] of points.entries()) {
      for (let j = i + 1; j < points.length && points[j].x - a.x < diameter; j++) {
        const b = points[j];
        if (Math.hypot(a.x - b.x, a.y - b.y) < a.radius + b.radius) overlaps++;
      }
    }
    return {
      engine: view.engine,
      order: view.graph.order,
      size: view.graph.size,
      nodes: view.graph.mapNodes((key, attributes) => attributes.id),
      overlaps,
      visibleDots: points.filter((p) => Number.isFinite(p.x) && Number.isFinite(p.y) && p.radius >= 1).length,
      prototypeKeys: Object.keys(Object.prototype),
      edges: view.graph.edges(),
      stats: view.stats,
      graphEngineMarker: document.getElementById('graph')?.dataset.engine,
      statusHidden: document.getElementById('status')?.hidden,
    };
  });
}

async function selectNode(page, node) {
  if (await page.locator('#preview').isVisible()) await page.locator('#preview-close').click();
  const { x, y } = await page.evaluate((nodeId) => {
    const { graph, renderer } = window.__PERSTATE_VIEW__;
    const key = graph.findNode((key, data) => data.id === nodeId);
    const point = renderer.graphToViewport(graph.getNodeAttributes(key));
    const box = document.getElementById('graph').getBoundingClientRect();
    return { x: point.x + box.left, y: point.y + box.top };
  }, node);
  // Sigma treats even clicks on different nodes within its timeout as a zoom.
  await page.waitForFunction(() => window.__PERSTATE_VIEW__.renderer.getMouseCaptor().clicks === 0);
  await page.mouse.click(x, y);
  await page.locator('#preview.visible').waitFor();
  return page.evaluate(() => ({
    title: document.getElementById('preview-title').textContent,
    text: document.getElementById('preview-content').textContent,
    unsafeElements: document.querySelectorAll('#preview-content script, #preview-content img, #preview-content iframe, #preview-content object, #preview-content svg').length,
    injected: Object.prototype.hasOwnProperty.call(globalThis, '__PERSTATE_INJECTED__'),
  }));
}

async function checkLabels(page, state, minCount = 1) {
  // Include the scheduled Sigma render after a camera or hover change.
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
  const { texts, overlaps, clipped, covered } = await measureLabels(page);
  assert.ok(texts.length >= minCount, `${state}: only ${texts.length} labels painted`);
  assert.equal(overlaps, 0, `${state}: overlapping text`);
  assert.equal(clipped, 0, `${state}: clipped text`);
  assert.equal(covered, 0, `${state}: text under an overlay`);
  assert.equal(texts.length, await page.evaluate(() => window.__PERSTATE_VIEW__.stats.visibleLabels), state);
  return texts;
}

async function checkAppearance(page, small) {
  const read = () => page.evaluate(() => {
    const { renderer, graph } = window.__PERSTATE_VIEW__;
    const dots = graph.mapNodes(id => renderer.getNodeDisplayData(id));
    return {
      ink: dots[0].color,
      colors: new Set(dots.map(dot => dot.color)).size,
      first: [dots[0].x, dots[0].y],
      night: document.getElementById('theme').getAttribute('aria-pressed'),
      legend: document.getElementById('legend').checkVisibility(),
    };
  });
  const before = await read();
  assert.equal(before.night, 'false');
  assert.equal(before.legend, small);
  await page.locator('#theme').click();
  await checkLabels(page, 'night mode', small ? 3 : 8);
  const night = await read();
  assert.equal(night.night, 'true');
  assert.notEqual(night.ink, before.ink);
  assert.deepEqual(night.first, before.first, 'theme change must not rerun the layout');
  await page.locator('#theme').click();
  assert.deepEqual(await read(), before);
  if (small) return;
  assert.equal(before.colors, 1);
  for (let i = 0; i < 2; i++) {
    await page.locator('#zoom-in').click();
    await page.waitForFunction(() => !window.__PERSTATE_VIEW__.renderer.getCamera().isAnimated());
  }
  await checkLabels(page, 'detail zoom');
  const detail = await read();
  assert.ok(detail.colors > 1 && detail.legend);
  await page.locator('#zoom-out').click();
  await page.waitForFunction(() => !window.__PERSTATE_VIEW__.renderer.getCamera().isAnimated());
  // Passing the overview threshold schedules a Sigma reindex. Wait for the
  // resulting frame before reading the normalized display coordinates.
  await checkLabels(page, 'back to overview', 8);
  assert.deepEqual(await read(), before);
  await page.locator('#fit').click();
  await page.waitForFunction(() => window.__PERSTATE_VIEW__.renderer.getCamera().ratio === 1);
  await checkLabels(page, 'reset overview', 8);
}

async function checkDenseLabels(page) {
  const target = await page.evaluate(() => {
    const { graph, renderer } = window.__PERSTATE_VIEW__;
    const rect = document.getElementById('graph').getBoundingClientRect();
    const point = graph.mapNodes((id, data) => ({ id, label: data.label, ...renderer.graphToViewport(data) }))
      .sort((a, b) => Math.hypot(a.x - 450, a.y - 340) - Math.hypot(b.x - 450, b.y - 340))[0];
    return { ...point, x: rect.x + point.x, y: rect.y + point.y };
  });
  await page.mouse.move(target.x, target.y);
  const hovered = await checkLabels(page, 'hover', 4);
  assert.equal(hovered.filter(text => text === target.label).length, 1);
  await page.mouse.click(target.x, target.y);
  await page.locator('#preview.visible').waitFor();
  await page.mouse.move(10, 70);
  const selected = await checkLabels(page, 'selected');
  assert.ok(selected.includes(target.label));
  const neighborhood = await page.evaluate(id => {
    const { graph } = window.__PERSTATE_VIEW__;
    return [id, ...graph.neighbors(id)].map(key => graph.getNodeAttribute(key, 'label'));
  }, target.id);
  assert.ok(selected.every(text => neighborhood.includes(text)), 'unrelated label in focus mode');
  await page.evaluate(() => window.__PERSTATE_VIEW__.renderer.emit('enterNode', { node: 'gate-0001' }));
  assert.ok((await checkLabels(page, 'hover during selection')).includes(target.label));
  await page.evaluate(() => window.__PERSTATE_VIEW__.renderer.emit('leaveNode', { node: 'gate-0001' }));
  await page.locator('#preview-close').click();
  await checkLabels(page, 'restored', 8);
  await page.evaluate(id => {
    const { renderer } = window.__PERSTATE_VIEW__;
    const { x, y } = renderer.getNodeDisplayData(id);
    renderer.getCamera().setState({ x, y, ratio: 0.32 });
  }, target.id);
  await checkLabels(page, 'panned and zoomed', 3);
  // If the selected dot is close to the outer edge, making space for a
  // side panel must not push the dot (or its only label) out of the view.
  await page.evaluate(() => {
    const r = window.__PERSTATE_VIEW__.renderer;
    const { width, height } = r.getDimensions();
    r.getCamera().setState(r.viewportToFramedGraph({ x: width - 100, y: height / 2 }));
  });
  await checkLabels(page, 'panned to margin');
  await selectNode(page, target.id);
  await page.mouse.move(12, 72);
  const atMargin = await checkLabels(page, 'selected at margin');
  assert.ok(atMargin.includes(target.label));
  await page.locator('#preview-close').click();
  await page.setViewportSize({ width: 390, height: 844 });
  await page.waitForFunction(() => window.__PERSTATE_VIEW__.renderer.getDimensions().width === 390);
  await checkLabels(page, 'narrow viewport');
  await page.locator('#fit').click();
  await page.waitForFunction(() => window.__PERSTATE_VIEW__.renderer.getCamera().ratio === 1);
  await checkLabels(page, 'narrow overview');
  assert.equal((await graphSnapshot(page)).overlaps, 0, 'dot sizes must refit on resize');
}

async function assertSmallInteractions(page) {
  const reducerSnapshot = () => page.evaluate(() => {
    const view = window.__PERSTATE_VIEW__;
    const nodeReducer = view.renderer.getSetting('nodeReducer');
    const edgeReducer = view.renderer.getSetting('edgeReducer');
    const nodeId = 'injection';
    const edgeId = 'entities/proto/links/to-alpha.md';
    return {
      node: nodeReducer(nodeId, view.graph.getNodeAttributes(nodeId)),
      edge: edgeReducer(edgeId, view.graph.getEdgeAttributes(edgeId)),
    };
  });
  const baselineReducers = await reducerSnapshot();

  const injection = await selectNode(page, 'injection');
  assert.match(injection.title, /<\/script><script>globalThis\.__PERSTATE_INJECTED__=1<\/script>/);
  assert.match(injection.text, /INJECTION BODY MUST RENDER AS SAFE TEXT 你好/);
  assert.match(injection.text, /<img src=x onerror=globalThis\.__PERSTATE_INJECTED__=2>/);
  assert.equal(injection.unsafeElements, 0);
  assert.equal(injection.injected, false);

  const unicode = await selectNode(page, 'unicode-节点');
  assert.match(unicode.title, /你好，Sigma 🌏/);
  assert.match(unicode.text, /你好，世界 🌏 · café · Καλημέρα/);
  const unicodeLabels = await checkLabels(page, 'Unicode detail at 2x');
  const label = unicodeLabels.find(text => text.startsWith('你好'));
  assert.ok(label?.endsWith('…') && !label.includes('\uFFFD'));
  assert.ok(unicode.title.length > label.length, 'preview keeps the full label');

  const prototype = await selectNode(page, '__proto__');
  assert.match(prototype.text, /PROTO CONTENT MUST REMAIN OWN DATA/);
  assert.match((await selectNode(page, '~__proto__')).text, /DISTINCT PREFIX CONTENT/);
  assert.match((await selectNode(page, 'constructor')).text, /CONSTRUCTOR CONTENT/);
  await selectNode(page, 'alpha');
  await page.getByRole('button', { name: 'self-loop' }).click();
  assert.match(await page.locator('#preview-content').textContent(), /SELF LOOP CONTENT/);

  const selectedEdge = 'entities/alpha/links/to-unicode-b.md';
  await page.evaluate((edgeId) => {
    window.__PERSTATE_VIEW__.renderer.emit('clickEdge', { edge: edgeId, event: null });
  }, selectedEdge);
  await page.locator('#preview.visible').waitFor();
  const edgePreview = await page.evaluate(() => ({
    title: document.getElementById('preview-title').textContent,
    text: document.getElementById('preview-content').textContent,
    relationshipCount: document.querySelectorAll('#preview-content .relationship-list li').length,
    selectedText: document.querySelector('#preview-content .relationship-list .selected')?.textContent || '',
    unsafeElements: document.querySelectorAll('#preview-content script, #preview-content img, #preview-content iframe, #preview-content object, #preview-content svg').length,
  }));
  assert.equal(edgePreview.title, 'alpha → unicode-节点');
  await checkLabels(page, 'parallel edge selection');
  assert.equal(edgePreview.relationshipCount, 2);
  assert.match(edgePreview.selectedText, /parallel-b/);
  assert.match(edgePreview.text, /PARALLEL EDGE B 你好/);
  assert.equal(edgePreview.unsafeElements, 0);
  await page.getByRole('button', { name: 'parallel-a' }).click();
  assert.match(await page.locator('#preview-content').textContent(), /PARALLEL EDGE A/);

  const selectedReducers = await reducerSnapshot();
  assert.notDeepEqual(selectedReducers, baselineReducers);
  await page.evaluate(() => {
    window.__PERSTATE_VIEW__.renderer.emit('clickStage', { event: null });
  });
  await page.locator('#preview').waitFor({ state: 'hidden' });
  assert.deepEqual(await reducerSnapshot(), baselineReducers);

  await selectNode(page, 'alpha');
  assert.notDeepEqual(await reducerSnapshot(), baselineReducers);
  await page.locator('#preview-close').click();
  await page.locator('#preview').waitFor({ state: 'hidden' });
  assert.deepEqual(await reducerSnapshot(), baselineReducers);
  const injected = await page.evaluate(() => Object.prototype.hasOwnProperty.call(globalThis, '__PERSTATE_INJECTED__'));
  assert.equal(injected, false);
}

async function assertVisibleFailures(browser, htmlPath) {
  const brokenPath = path.join(path.dirname(htmlPath), 'truncated.html');
  const html = fs.readFileSync(htmlPath, 'utf8');
  fs.writeFileSync(brokenPath, html.replace(/(id="graph-data">)[\s\S]*?<\/script>/, '$1ew==</script>'));
  for (const stage of ['data', 'webgl', 'dependency']) {
    const page = await browser.newPage();
    await page.route('https://esm.sh/**', (route) => route.abort());
    if (stage === 'webgl') {
      await page.addInitScript(() => { HTMLCanvasElement.prototype.getContext = () => null; });
    }
    await page.goto(pathToFileURL(stage === 'data' ? brokenPath : htmlPath).href);
    await page.locator('#status.error').waitFor({ timeout: 5000 });
    assert.equal(await page.locator('#status').getAttribute('data-stage'), stage);
    const failure = await page.evaluate(async () => {
      const view = window.__PERSTATE_VIEW__;
      return {
        stage: await view.ready.then(() => 'unexpected success', (error) => error.stage),
        message: view.stats.error,
        started: Boolean(view.renderer),
      };
    });
    assert.equal(failure.stage, stage);
    assert.ok(failure.message.startsWith(`${stage}: `));
    assert.equal(failure.started, false);
    await page.close();
  }
}

async function checkClusters(page, stats) {
  assert.equal(await page.locator('#theme').getAttribute('aria-pressed'), 'true');
  assert.equal(await page.locator('html.night').count(), 1);
  assert.equal(stats.communities, 3);
  assert.equal(stats.bridges, 3);
  assert.equal(stats.unassigned, 1);
  const membership = () => page.evaluate(() => {
    const { graph } = window.__PERSTATE_VIEW__;
    return Object.fromEntries(graph.mapNodes((id, a) => [id, a.community ?? null]));
  });
  const grouped = await membership();
  assert.equal(grouped.alone, null);
  assert.equal(new Set([grouped.east, grouped.north, grouped.west]).size, 3);
  for (const [id, group] of Object.entries(grouped)) assert.equal(group, grouped[id.split('-')[0]]);
  assert.deepEqual((await checkLabels(page, 'modules')).sort(), ['M01', 'M02', 'M03']);
  assert.equal(await page.locator('#legend button').count(), 3);
  await page.locator('#legend button').first().click();
  await page.waitForFunction(() => {
    const c = window.__PERSTATE_VIEW__.renderer.getCamera();
    return c.ratio < 1 && !c.isAnimated();
  });
  await checkLabels(page, 'module detail');
  await page.locator('#theme').click();
  assert.equal(await page.locator('#theme').getAttribute('aria-pressed'), 'false');
  assert.deepEqual(await membership(), grouped);
  await page.locator('#fit').click();
  await page.waitForFunction(() => window.__PERSTATE_VIEW__.renderer.getCamera().ratio === 1);
  await checkLabels(page, 'day modules', 3);
  await selectNode(page, 'north');
  assert.match(await page.locator('#preview-kind').textContent(), /^M0[1-3] · concept$/);
}

async function runFixture(browser, rendered, timeout) {
  const small = rendered.expected.name === 'small';
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, deviceScaleFactor: small ? 2 : 1 });
  const page = await context.newPage();
  await installLabelProbe(page);
  page.setDefaultTimeout(timeout);
  const diagnostics = { pageerror: [], consoleError: [], requestFailed: [] };
  page.on('pageerror', (error) => diagnostics.pageerror.push(error.stack || error.message));
  page.on('console', (message) => {
    if (message.type() === 'error') diagnostics.consoleError.push(message.text());
  });
  page.on('requestfailed', (request) => {
    diagnostics.requestFailed.push(`${request.url()} (${request.failure()?.errorText || 'unknown'})`);
  });

  await page.goto(pathToFileURL(rendered.htmlPath).href, { waitUntil: 'domcontentloaded', timeout });
  await waitForReady(page, timeout);
  const snapshot = await graphSnapshot(page);
  const expectedNodes = [...rendered.expected.nodes].sort();
  const expectedEdges = [...rendered.expected.legalEdges].sort();

  assert.equal(snapshot.engine, 'sigma');
  assert.equal(snapshot.graphEngineMarker, 'sigma');
  assert.equal(snapshot.order, expectedNodes.length);
  assert.equal(snapshot.size, expectedEdges.length);
  assert.deepEqual([...snapshot.nodes].sort(), expectedNodes);
  assert.deepEqual([...snapshot.edges].sort(), expectedEdges);
  assert.equal(snapshot.stats.nodes, expectedNodes.length);
  assert.equal(snapshot.stats.edges, expectedEdges.length);
  assert.equal(snapshot.stats.skippedEdges, rendered.expected.skippedEdges);
  assert.equal(snapshot.stats.partial, false);
  assert.equal(snapshot.stats.error, null);
  assert.ok(Number.isFinite(snapshot.stats.layoutMs));
  assert.deepEqual(snapshot.prototypeKeys, []);
  assert.equal(snapshot.visibleDots, expectedNodes.length);
  assert.equal(snapshot.stats.overlapPairs, snapshot.overlaps);
  assert.equal(snapshot.overlaps, 0);
  assert.equal(snapshot.statusHidden, true);

  if (rendered.expected.count) {
    const clustered = rendered.expected.count === 128;
    assert.equal(snapshot.stats.communities, clustered ? 128 : undefined);
    assert.equal(snapshot.stats.unassigned, clustered ? 1 : undefined);
    assert.equal(await page.locator('html.night').count(), 1);
    assert.equal(await page.locator('#legend button').count(), clustered ? 8 : 0);
    const assigned = await page.evaluate(() => window.__PERSTATE_VIEW__.graph.filterNodes((id, data) => data.community != null).length);
    assert.equal(assigned, clustered ? 256 : 0);
    await checkLabels(page, rendered.expected.name);
  } else if (rendered.expected.name === 'clusters') {
    await checkClusters(page, snapshot.stats);
  } else {
    assert.equal(snapshot.stats.communities, undefined);
    await checkLabels(page, 'overview', small ? 3 : 8);
    await checkAppearance(page, small);
    if (small) await assertSmallInteractions(page);
    else await checkDenseLabels(page);
  }
  await page.waitForTimeout(100);
  assert.deepEqual(diagnostics.pageerror, [], `pageerror:\n${diagnostics.pageerror.join('\n')}`);
  assert.deepEqual(diagnostics.consoleError, [], `console.error:\n${diagnostics.consoleError.join('\n')}`);
  assert.deepEqual(diagnostics.requestFailed, [], `requestfailed:\n${diagnostics.requestFailed.join('\n')}`);

  await context.close();
  if (rendered.expected.name === 'small') await assertVisibleFailures(browser, rendered.htmlPath);
  return {
    fixture: rendered.expected.name,
    url: pathToFileURL(rendered.htmlPath).href,
    engine: snapshot.engine,
    order: snapshot.order,
    size: snapshot.size,
    stats: snapshot.stats,
    diagnostics: {
      pageerror: diagnostics.pageerror.length,
      consoleError: diagnostics.consoleError.length,
      requestFailed: diagnostics.requestFailed.length,
    },
  };
}

const options = parseArguments();
const fixtures = options.mode === 'all' ? [{ name: 'small' }, { name: 'gate' }, { name: 'clusters' }] : [{ name: options.mode }];
if (options.mode === 'all' || options.mode === 'clusters') {
  fixtures.push({ name: 'at-limit', count: 128 }, { name: 'above-limit', count: 129 });
}
const timeout = Number(process.env.PERSTATE_VIEW_TIMEOUT_MS || (options.mode === 'small' ? 120000 : 240000));
assert.ok(Number.isInteger(timeout) && timeout > 0, 'PERSTATE_VIEW_TIMEOUT_MS 必须是正整数');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'perstate-view-smoke-'));
const renderedFixtures = [];
let browser;

try {
  for (const fixture of fixtures) renderedFixtures.push(await renderFixture(root, fixture));
  browser = await chromium.launch({
    headless: true,
    args: ['--enable-webgl', '--ignore-gpu-blocklist', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'],
  });
  const results = [];
  for (const rendered of renderedFixtures) results.push(await runFixture(browser, rendered, timeout));
  console.log(JSON.stringify({ mode: options.mode, results }, null, 2));
} finally {
  if (browser) await browser.close();
  if (options.keep) {
    console.error(`fixtures kept at ${root}`);
  } else {
    fs.rmSync(root, { recursive: true, force: true });
  }
}
