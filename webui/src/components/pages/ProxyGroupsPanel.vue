<script setup lang="ts">
import { t } from "@/i18n";
import { computed, onActivated, onBeforeUnmount, onDeactivated, ref, watch } from "vue";
import { Copy, RefreshCw, Route } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import Card from "@/components/ui/Card.vue";
import SearchField from "@/components/ui/SearchField.vue";
import { buildNodeDelayStats, nodeDelayQualityLabel, parseNodeTestAll, sanitizeNodeText, type NodeDelayEntry } from "@/composables/nodeDelayParsers";
import { parseProxyGroupsSnapshot, sanitizeProxyName, type ProxyGroupSummary } from "@/composables/proxyGroupParsers";
import { useActionLock } from "@/composables/useActionLock";
import { useMagicNet } from "@/composables/useMagicNet";
import { useVisibilityTask } from "@/composables/useVisibilityTask";
import { copyText, execFailed, shellQuote } from "@/utils";
import { matchingProxyGroups, matchingProxyGroupNodes, proxyDisplayName, proxyNameLabel } from "./proxyGroupView";

const { runCli, state } = useMagicNet();
const { isRunning, withAction } = useActionLock();
const rawOutput = ref("");
const copied = ref(false);
const groupQuery = ref("");
const groupDelays = ref(new Map<string, NodeDelayEntry[]>());
const selectionMessage = ref("");
const extraGroupLimit = ref(0);
const nodeLimits = ref(new Map<string, number>());
let active = true;
let disposed = false;
let activatedOnce = false;
let snapshotVersion = 0;
let refreshQueued = false;

const snapshot = computed(() => parseProxyGroupsSnapshot(rawOutput.value));
const primaryGroups = computed(() => {
  const groups = new Map(snapshot.value?.groups.map((group) => [group.name, group]));
  const proxy = groups.get("proxy");
  if (!proxy) return [];
  const children = proxy.proxies.flatMap((name) => {
    const group = groups.get(name);
    return group && name !== "proxy-auto" ? [group] : [];
  });
  return [proxy, ...children];
});
const filteredGroups = computed(() => matchingProxyGroups(snapshot.value?.groups || [], groupQuery.value));
const visibleGroups = computed(() => {
  const primary = groupQuery.value.trim() ? [] : primaryGroups.value;
  const preferred = new Set(primary.map((group) => group.name));
  const additional = filteredGroups.value.filter((group) => !preferred.has(group.name));
  const initial = groupQuery.value.trim() || !primary.length ? 8 : 0;
  return [...primary, ...additional.slice(0, initial + extraGroupLimit.value)];
});
watch(groupQuery, () => {
  extraGroupLimit.value = 0;
  nodeLimits.value = new Map();
});

function currentRead(version: number): boolean {
  return active && !disposed && version === snapshotVersion;
}

function publishGroups(output: string): void {
  rawOutput.value = output;
  copied.value = false;
  groupDelays.value.clear();
}

async function refreshGroups(): Promise<void> {
  if (!active || disposed) return;
  if (isRunning("proxy-groups-refresh") || isRunning("proxy-groups-select")) {
    refreshQueued = true;
    return;
  }
  refreshQueued = false;
  try {
    await withAction("proxy-groups-refresh", async () => {
      const version = ++snapshotVersion;
      const output = await runCli("api proxies", t("读取代理组"));
      if (currentRead(version)) publishGroups(output);
    });
  } finally {
    // A return to the page during an older read still needs one fresh observation.
    if (refreshQueued && active && !disposed) void refreshGroups();
  }
}

async function testGroup(group: ProxyGroupSummary): Promise<void> {
  const nodes = group.proxies.slice(0, 16);
  if (!nodes.length) return;
  await withAction(`proxy-group-test-${group.name}`, async () => {
    const version = snapshotVersion;
    const output = await runCli(`node test-all ${nodes.map(shellQuote).join(" ")}`, t("测速 {name}", { name: group.name }));
    if (!currentRead(version)) return;
    const requested = new Set(nodes);
    const entries = parseNodeTestAll(output).filter((entry) => requested.has(entry.node));
    groupDelays.value.set(group.name, entries);
  });
}

function requestUseFastest(group: ProxyGroupSummary): void {
  const fastest = groupDelayStats(group).fastest;
  if (!fastest) {
    state.output = t("请先测速本组，且至少需要一个可用节点。");
    return;
  }
  void selectNode(group, fastest.node);
}

function groupDelayStats(group: ProxyGroupSummary) {
  return buildNodeDelayStats(groupDelays.value.get(group.name) || []);
}

function visibleGroupNodes(group: ProxyGroupSummary): string[] {
  return matchingProxyGroupNodes(group, groupQuery.value).slice(0, nodeLimits.value.get(group.name) ?? 9);
}

function remainingGroupNodes(group: ProxyGroupSummary): number {
  return matchingProxyGroupNodes(group, groupQuery.value).length - visibleGroupNodes(group).length;
}

function showMoreNodes(group: ProxyGroupSummary): void {
  nodeLimits.value.set(group.name, (nodeLimits.value.get(group.name) ?? 9) + 9);
}

async function selectNode(group: ProxyGroupSummary, node: string): Promise<void> {
  if (isRunning("proxy-groups-refresh") || isRunning("proxy-groups-select") ||
      group.type.toLowerCase() !== "selector" || node === group.now) return;
  if (!group.name.trim() || !node.trim() || group.name.length > 180 || node.length > 240) {
    selectionMessage.value = t("代理组或节点名称为空/过长，已拒绝执行。");
    return;
  }
  selectionMessage.value = "";
  try {
    await withAction("proxy-groups-select", async () => {
      const version = ++snapshotVersion;
      const result = await runCli(`api select ${shellQuote(group.name)} ${shellQuote(node)}`, t("切换代理节点"));
      if (!currentRead(version)) return;
      if (execFailed(result)) {
        selectionMessage.value = t("未能切换节点。");
        return;
      }
      const refreshed = await runCli("api proxies", t("刷新代理组"), true);
      if (!currentRead(version)) return;
      const readback = execFailed(refreshed) ? null : parseProxyGroupsSnapshot(refreshed);
      if (readback) publishGroups(refreshed);
      if (readback?.groups.find((entry) => entry.name === group.name)?.now !== node) {
        selectionMessage.value = t("未能确认节点已切换，请刷新。");
      }
    });
  } finally {
    if (refreshQueued && active && !disposed) void refreshGroups();
  }
}

async function copyReport(): Promise<void> {
  const report = visibleGroups.value.flatMap((group) => {
    const stats = groupDelayStats(group);
    const delays = groupDelays.value.get(group.name) || [];
    return [
      `${sanitizeProxyName(group.name)} type=${group.type} now=${sanitizeProxyName(group.now || "none")} count=${group.proxies.length}`,
      `delay_tested=${stats.tested} usable=${stats.usable} failed=${stats.failed} median_ms=${stats.medianMillis ?? "none"} parsed_usable_percent=${stats.usablePercent} fastest=${stats.fastest ? `${sanitizeNodeText(stats.fastest.node)} ${sanitizeNodeText(stats.fastest.summary)}` : "none"}`,
      ...visibleGroupNodes(group).map((node) => {
        const delay = delays.find((entry) => entry.node === node);
        return `  - ${sanitizeProxyName(node)}${delay ? ` delay=${sanitizeNodeText(delay.summary)} quality=${delay.quality}` : ""}`;
      })
    ];
  }).join("\n");
  copied.value = await copyText(report);
  state.output = copied.value ? t("代理组报告已复制。") : t("剪贴板不可用，代理组报告未复制。");
}

const { target: visibilityTarget, started: observationStarted } = useVisibilityTask(refreshGroups);
onActivated(() => {
  active = true;
  // The first visible load belongs to useVisibilityTask; do not duplicate it.
  if (activatedOnce && observationStarted.value) void refreshGroups();
  activatedOnce = true;
});
onDeactivated(() => {
  active = false;
  snapshotVersion += 1;
  refreshQueued = false;
});
onBeforeUnmount(() => {
  active = false;
  disposed = true;
  snapshotVersion += 1;
  refreshQueued = false;
});
</script>

<template>
  <div ref="visibilityTarget" class="mn-deferred-region">
    <Card class="proxy-groups-surface grid gap-5">
    <div class="proxy-groups-toolbar flex flex-wrap items-start justify-between gap-3">
      <div class="min-w-0">
        <h3 class="inline-flex items-center gap-2 text-base font-semibold"><Route :size="17" /> {{ t("代理组") }}</h3>

      </div>
      <div class="flex gap-2">
        <Button size="sm" variant="outline" :loading="isRunning('proxy-groups-refresh')" :disabled="isRunning('proxy-groups-select')" @click="refreshGroups">
          <RefreshCw :size="15" />{{ t("刷新") }} </Button>
      </div>
    </div>

    <div class="proxy-groups-search grid gap-2 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-center">
      <SearchField v-model="groupQuery" :placeholder="t('搜索代理组或节点')" />
      <span class="text-sm text-[var(--mn-ink-muted)]">
        {{ t("{visible} / {total} 组", { visible: visibleGroups.length, total: filteredGroups.length }) }} </span>
    </div>

    <p v-if="selectionMessage || isRunning('proxy-groups-select')" role="status" class="text-sm">
      {{ selectionMessage || t("切换代理节点") }}
    </p>

    <div v-if="visibleGroups.length" class="proxy-groups-list grid gap-3">
      <details v-for="(group, index) in visibleGroups" :key="group.name"
        :open="index === 0 || !!groupQuery.trim()" class="proxy-group min-w-0 border-t border-[var(--mn-border)]">
        <summary class="proxy-group-heading min-w-0 cursor-pointer py-3">
          <h4 class="inline break-words text-base font-semibold">{{ proxyNameLabel(group.name) }}</h4>
          <span class="block break-words text-sm text-[var(--mn-ink-muted)]">
            {{ t("当前选择") }} · {{ proxyDisplayName(group.now || t("未选择")) }}
          </span>
        </summary>
        <div class="proxy-node-list grid gap-2 md:grid-cols-3">
          <button
            v-for="node in visibleGroupNodes(group)"
            :key="`${group.name}-${node}`"
            class="proxy-node grid min-h-12 gap-1 rounded-[var(--mn-radius-md)] px-4 py-3 text-left text-sm"
            :aria-pressed="node === group.now"
            type="button"
            :disabled="node === group.now || group.type.toLowerCase() !== 'selector' || isRunning('proxy-groups-select') || isRunning('proxy-groups-refresh')"
            @click="selectNode(group, node)"
          >
            <span class="proxy-node-name break-words">{{ proxyDisplayName(node) }}</span>
            <span v-if="node === group.now" class="proxy-node-selected mt-1 text-xs">{{ t("已选择") }}</span>
            <span v-if="groupDelays.get(group.name)?.find((entry) => entry.node === node)" class="proxy-node-delay mt-1 text-xs text-[var(--mn-ink-muted)]">
              {{ sanitizeNodeText(groupDelays.get(group.name)?.find((entry) => entry.node === node)?.summary || "") }}
              · {{ nodeDelayQualityLabel(groupDelays.get(group.name)?.find((entry) => entry.node === node)?.quality || "failed") }}
            </span>
          </button>
        </div>
        <Button v-if="remainingGroupNodes(group) > 0" class="mt-3 w-full" size="sm" variant="ghost" @click="showMoreNodes(group)">
          {{ t("显示更多节点（还有 {count} 个）", { count: remainingGroupNodes(group) }) }}
        </Button>
        <details class="mt-2">
          <summary class="cursor-pointer py-2 text-sm">{{ t("测速与诊断") }}</summary>
        <div class="proxy-group-tools mb-2 grid gap-2 sm:grid-cols-[minmax(0,1fr)_auto_auto] sm:items-center">
          <p class="text-xs text-[var(--mn-ink-muted)]">
            <template v-if="groupDelayStats(group).tested"> {{ t("已测 {tested} · 可用 {usable} · 最快 {fastest}", { tested: groupDelayStats(group).tested, usable: groupDelayStats(group).usable, fastest: groupDelayStats(group).fastest?.summary || t("无") }) }}
            </template>
            <template v-else>{{ t("可测速本组前 16 个节点。") }}</template>
          </p>
          <Button size="sm" variant="outline" :loading="isRunning(`proxy-group-test-${group.name}`)" @click="testGroup(group)">{{ t("测速本组") }}</Button>
          <Button size="sm" variant="secondary" :disabled="!groupDelayStats(group).fastest || group.type.toLowerCase() !== 'selector' || isRunning('proxy-groups-select') || isRunning('proxy-groups-refresh')" @click="requestUseFastest(group)">{{ t("使用最快") }}</Button>
        </div>
        </details>
      </details>
      <Button v-if="filteredGroups.length > visibleGroups.length" variant="outline" @click="extraGroupLimit += 8">
        {{ t("显示更多组（还有 {count} 组）", { count: filteredGroups.length - visibleGroups.length }) }}
      </Button>
    </div>
    <div v-else-if="snapshot" class="mn-empty py-6" role="status">
      <p>{{ groupQuery.trim() ? t("没有匹配项") : t("暂无可用代理组") }}</p>
      <Button v-if="groupQuery.trim()" class="mt-3" variant="outline" @click="groupQuery = ''">{{ t("清除搜索") }}</Button>
    </div>
    <p v-else-if="isRunning('proxy-groups-refresh')" class="py-4 text-sm text-[var(--mn-ink-muted)]" role="status">{{ t("正在读取代理组…") }}</p>
    <div v-else-if="rawOutput" class="grid gap-2" role="status">
      <p class="text-sm text-[var(--mn-warning)]">{{ t("未能读取代理组，请刷新重试。") }}</p>
      <pre class="max-h-48 overflow-auto rounded-md bg-[var(--mn-carrier-deep)] p-3 text-xs leading-6 text-[var(--mn-ink-soft)] whitespace-pre-wrap">{{ rawOutput }}</pre>
    </div>
    <Button v-if="visibleGroups.length" class="justify-self-start" size="sm" variant="ghost" @click="copyReport">
      <Copy :size="15" />{{ copied ? t("已复制") : t("复制代理组报告") }}
    </Button>
    </Card>
  </div>
</template>

<style scoped>
.proxy-node { border: 0; background: var(--mn-surface-sunken); color: var(--mn-ink-soft); cursor: pointer; transition: background-color 160ms ease-out; }
.proxy-node[aria-pressed="true"] { background: var(--mn-accent-soft); color: var(--mn-primary-strong); }
.proxy-node[aria-pressed="true"] > span { color: inherit; }
.proxy-node:disabled { cursor: default; }
.proxy-node:disabled:not([aria-pressed="true"]) { opacity: .55; }
.proxy-node:focus-visible { outline: 2px solid var(--mn-focus); outline-offset: 2px; }
@media (hover: hover) { .proxy-node:hover:not(:disabled) { background: var(--mn-carrier-deep); } }
@media (max-width: 640px) {
  .proxy-groups-surface { gap: 20px; padding: 0; border: 0; border-radius: 0; background: transparent; box-shadow: none; }
  .proxy-groups-toolbar { align-items: center; gap: 8px; }
  .proxy-groups-toolbar h3 { font-size: .8125rem; font-weight: 500; color: var(--mn-ink-muted); }
  .proxy-groups-toolbar > div:last-child { flex-wrap: wrap; gap: 4px; }
  .proxy-groups-toolbar :deep(button) { min-height: 44px; padding-inline: 12px; }
  .proxy-groups-search { position: relative; grid-template-columns: minmax(0, 1fr); gap: 8px; }
  .proxy-groups-search > span { text-align: end; font-size: .75rem; font-variant-numeric: tabular-nums; }
  .proxy-group:first-child { padding-top: 0; border-top: 0; }
  .proxy-group-heading h4 { font-size: 1rem; line-height: 1.5; overflow-wrap: anywhere; }
  .proxy-group-tools { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; margin-bottom: 12px; }
  .proxy-group-tools > p { grid-column: 1 / -1; font-size: .75rem; line-height: 1.6; }
  .proxy-group-tools :deep(button) { min-width: 0; min-height: 44px; white-space: normal; overflow-wrap: anywhere; }
  .proxy-node-list { gap: 0; }
  .proxy-node { position: relative; min-width: 0; min-height: 60px; gap: 4px; padding: 14px 42px 14px 12px; border-bottom: 1px solid var(--mn-border); border-radius: 0; background: transparent; }
  .proxy-node::after { content: ""; position: absolute; top: 22px; inset-inline-end: 14px; width: 14px; height: 14px; border: 1px solid var(--mn-ink-faint); border-radius: 50%; }
  .proxy-node[aria-pressed="true"] { border-radius: 12px; border-bottom-color: transparent; background: var(--mn-surface-raised); color: var(--mn-ink); }
  .proxy-node[aria-pressed="true"]::after { border-color: currentColor; background: currentColor; box-shadow: inset 0 0 0 3px var(--mn-surface-raised); }
  .proxy-node-name { min-width: 0; overflow-wrap: anywhere; line-height: 1.6; }
  .proxy-node-selected, .proxy-node-delay { margin-top: 0; line-height: 1.6; }
}
@media (forced-colors: active) {
  .proxy-node { border: 1px solid ButtonText; }
  .proxy-node[aria-pressed="true"] { outline: 2px solid Highlight; outline-offset: -2px; color: CanvasText; }
}
</style>
