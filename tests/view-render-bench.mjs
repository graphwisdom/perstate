#!/usr/bin/env node
// tests/view-render-bench.mjs — 基于 window.__PERSTATE_VIEW__.ready 的浏览器渲染基准
// 用法: node tests/view-render-bench.mjs <html-path|file-url> [--runs N]

import assert from 'node:assert/strict';
import path from 'node:path';
import process from 'node:process';
import { performance } from 'node:perf_hooks';
import { pathToFileURL } from 'node:url';

process.env.PLAYWRIGHT_BROWSERS_PATH ||= '0';
const { chromium } = await import('playwright');

function usage(message) {
  if (message) console.error(message);
  console.error('用法: node tests/view-render-bench.mjs <html-path|file-url> [--runs N]');
  process.exit(1);
}

function parsePositiveInteger(value, name) {
  if (!/^\d+$/.test(String(value)) || Number(value) < 1) usage(`${name} 必须是正整数`);
  return Number(value);
}

function percentile(values, percent) {
  const sorted = [...values].sort((left, right) => left - right);
  const index = Math.max(0, Math.ceil(percent / 100 * sorted.length) - 1);
  return sorted[index];
}

function round(value) {
  return Math.round(value * 10) / 10;
}

const args = process.argv.slice(2);
let input = '';
let runs = parsePositiveInteger(process.env.PERSTATE_VIEW_BENCH_RUNS || '3', 'PERSTATE_VIEW_BENCH_RUNS');
for (let index = 0; index < args.length; index++) {
  const argument = args[index];
  if (argument === '--runs') {
    if (index + 1 >= args.length) usage('--runs 缺少值');
    runs = parsePositiveInteger(args[++index], '--runs');
  } else if (!input) {
    input = argument;
  } else {
    usage(`未知参数: ${argument}`);
  }
}
if (!input) usage();

const url = /^[a-zA-Z][a-zA-Z\d+.-]*:/.test(input)
  ? input
  : pathToFileURL(path.resolve(input)).href;
const timeout = parsePositiveInteger(process.env.PERSTATE_VIEW_TIMEOUT_MS || '180000', 'PERSTATE_VIEW_TIMEOUT_MS');
const browser = await chromium.launch({
  headless: true,
  args: ['--enable-webgl', '--ignore-gpu-blocklist', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'],
});
const samples = [];

try {
  for (let run = 1; run <= runs; run++) {
    const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    const page = await context.newPage();
    page.setDefaultTimeout(timeout);
    const diagnostics = [];
    page.on('pageerror', (error) => diagnostics.push(`pageerror: ${error.stack || error.message}`));
    page.on('console', (message) => {
      if (message.type() === 'error') diagnostics.push(`console.error: ${message.text()}`);
    });
    page.on('requestfailed', (request) => {
      diagnostics.push(`requestfailed: ${request.url()} (${request.failure()?.errorText || 'unknown'})`);
    });

    const started = performance.now();
    await page.goto(url, { waitUntil: 'domcontentloaded', timeout });
    await page.waitForFunction(() => Boolean(window.__PERSTATE_VIEW__?.ready), undefined, { timeout });
    await page.evaluate(async () => {
      await window.__PERSTATE_VIEW__.ready;
      return true;
    });
    const totalMs = round(performance.now() - started);
    const snapshot = await page.evaluate(() => {
      const view = window.__PERSTATE_VIEW__;
      return {
        engine: view.engine,
        nodes: view.graph.order,
        edges: view.graph.size,
        stats: view.stats,
      };
    });

    assert.equal(snapshot.engine, 'sigma');
    assert.equal(snapshot.stats.nodes, snapshot.nodes);
    assert.equal(snapshot.stats.edges, snapshot.edges);
    assert.equal(snapshot.stats.error, null);
    assert.equal(snapshot.stats.partial, false);
    assert.ok(Number.isFinite(snapshot.stats.layoutMs));
    assert.ok(Number.isInteger(snapshot.stats.overlapPairs));
    assert.deepEqual(diagnostics, [], diagnostics.join('\n'));

    samples.push({
      run,
      totalMs,
      nodes: snapshot.nodes,
      edges: snapshot.edges,
      layoutMs: snapshot.stats.layoutMs,
      overlapPairs: snapshot.stats.overlapPairs,
      partial: snapshot.stats.partial,
    });
    console.error(`run ${run}/${runs}: total=${totalMs}ms layout=${snapshot.stats.layoutMs}ms nodes=${snapshot.nodes} edges=${snapshot.edges} overlap=${snapshot.stats.overlapPairs}`);
    await context.close();
  }
} finally {
  await browser.close();
}

const nodeCounts = new Set(samples.map((sample) => sample.nodes));
const edgeCounts = new Set(samples.map((sample) => sample.edges));
assert.equal(nodeCounts.size, 1, '各轮节点数不一致');
assert.equal(edgeCounts.size, 1, '各轮边数不一致');

const totalSamples = samples.map((sample) => sample.totalMs);
const layoutSamples = samples.map((sample) => sample.layoutMs);
const overlapSamples = samples.map((sample) => sample.overlapPairs);
const report = {
  url,
  engine: 'sigma',
  runs,
  samples,
  timingMs: {
    samples: totalSamples,
    p50: percentile(totalSamples, 50),
    p95: percentile(totalSamples, 95),
  },
  nodes: samples[0].nodes,
  edges: samples[0].edges,
  layoutMs: {
    samples: layoutSamples,
    p50: percentile(layoutSamples, 50),
    p95: percentile(layoutSamples, 95),
  },
  overlapPairs: {
    samples: overlapSamples,
    max: Math.max(...overlapSamples),
  },
};
console.log(JSON.stringify(report, null, 2));
