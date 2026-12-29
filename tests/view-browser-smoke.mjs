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

process.env.PLAYWRIGHT_BROWSERS_PATH ||= '0';
const { chromium } = await import('playwright');
const execFileAsync = promisify(execFile);
const PROJECT_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const VIEW_SCRIPT = path.join(PROJECT_ROOT, 'scripts', 'perstate-view.sh');
const VALID_MODES = new Set(['small', 'gate', 'all']);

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
  if (!VALID_MODES.has(mode)) throw new Error(`--mode 必须是 small、gate 或 all，实际为 ${mode}`);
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
    ['unicode-node', 'unicode-节点', '你好，Sigma 🌏', 'technology', '# Unicode\n\n你好，世界 🌏 · café · Καλημέρα'],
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

async function renderFixture(root, fixture) {
  const graphDir = path.join(root, `${fixture.name}-graph`);
  const htmlPath = path.join(root, `${fixture.name}-view.html`);
  const expected = fixture.name === 'small' ? createSmallFixture(graphDir) : createGateFixture(graphDir);
  await execFileAsync('bash', [
    VIEW_SCRIPT,
    '--worktree', graphDir,
    '--session-id', `smoke-${fixture.name}`,
    '--output', htmlPath,
    '--no-open',
  ], { maxBuffer: 10 * 1024 * 1024 });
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

async function runFixture(browser, rendered, timeout) {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  const page = await context.newPage();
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

  if (rendered.expected.name === 'small') await assertSmallInteractions(page);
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
const fixtures = options.mode === 'all' ? [{ name: 'small' }, { name: 'gate' }] : [{ name: options.mode }];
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
