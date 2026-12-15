#!/usr/bin/env node
/**
 * Collect a platform-aware estimate of memory available to a heavy compiler.
 *
 * Raw free-page counts are not an admission signal on systems such as macOS,
 * where inactive and compressed pages remain reclaimable. Callers therefore
 * receive both the selected value and its provenance/reliability.
 */

'use strict'

const fs = require('fs')
const os = require('os')
const { execFileSync } = require('child_process')

const MIB = 1024 * 1024
const GIB = 1024 * 1024 * 1024
const DEFAULT_MIN_AVAILABLE_GIB = 4
const DEFAULT_MIN_AVAILABLE_FRACTION = 0.1
const DEFAULT_MAX_SWAP_RATE_MIB_S = 32
const DEFAULT_SWAP_EXHAUSTION_FREE_GIB = 2
const DEFAULT_SWAP_EXHAUSTION_MIN_RATE_MIB_S = 8
const SWAP_UNIT_BYTES = { K: 1024, M: MIB, G: GIB, T: 1024 * GIB }

function parseMacOsAvailableMemory(output, totalMemoryBytes) {
  const match = output.match(/System-wide memory free percentage:\s*([0-9]+(?:\.[0-9]+)?)%/i)
  if (!match) throw new Error('memory_pressure did not report a free percentage')
  const fraction = Number(match[1]) / 100
  if (!Number.isFinite(fraction) || fraction < 0 || fraction > 1) {
    throw new Error(`memory_pressure returned invalid percentage ${match[1]}`)
  }
  return Math.round(totalMemoryBytes * fraction)
}

function parseLinuxAvailableMemory(text) {
  const match = text.match(/^MemAvailable:\s+(\d+)\s+kB$/m)
  if (!match) throw new Error('/proc/meminfo does not contain MemAvailable')
  return Number(match[1]) * 1024
}

function collectMacOsAvailableMemory(totalMemoryBytes) {
  try {
    const output = execFileSync('/usr/bin/memory_pressure', ['-Q'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    })
    return {
      availableMemoryBytes: parseMacOsAvailableMemory(output, totalMemoryBytes),
      provenance: 'macos_memory_pressure',
      reliable: true,
      error: '',
    }
  } catch (error) {
    return {
      availableMemoryBytes: os.freemem(),
      provenance: 'node_raw_free_fallback',
      reliable: false,
      error: `macOS available-memory collection failed: ${error.message}`,
    }
  }
}

function collectLinuxAvailableMemory() {
  try {
    const text = fs.readFileSync('/proc/meminfo', 'utf8')
    return {
      availableMemoryBytes: parseLinuxAvailableMemory(text),
      provenance: 'linux_memavailable',
      reliable: true,
      error: '',
    }
  } catch (error) {
    return {
      availableMemoryBytes: os.freemem(),
      provenance: 'node_raw_free_fallback',
      reliable: false,
      error: `Linux available-memory collection failed: ${error.message}`,
    }
  }
}

function collectAvailableMemory(platform = process.platform, totalMemoryBytes = os.totalmem()) {
  if (platform === 'darwin') return collectMacOsAvailableMemory(totalMemoryBytes)
  if (platform === 'linux') return collectLinuxAvailableMemory()
  if (platform === 'win32') {
    return {
      availableMemoryBytes: os.freemem(),
      provenance: 'windows_available_physical',
      reliable: true,
      error: '',
    }
  }
  return {
    availableMemoryBytes: os.freemem(),
    provenance: 'node_raw_free_fallback',
    reliable: false,
    error: `no reviewed available-memory collector for platform ${platform}`,
  }
}

function parseMacOsVmStat(text) {
  const pageMatch = String(text || '').match(/page size of (\d+) bytes/i)
  const swapins = String(text || '').match(/^Swapins:\s+(\d+)\.?$/m)
  const swapouts = String(text || '').match(/^Swapouts:\s+(\d+)\.?$/m)
  const pageouts = String(text || '').match(/^Pageouts:\s+(\d+)\.?$/m)
  if (!pageMatch || !swapins || !swapouts || !pageouts) {
    throw new Error('vm_stat output is missing page size or swap/pageout counters')
  }
  const compressor = String(text || '').match(/^Pages occupied by compressor:\s+(\d+)\.?$/m)
  return {
    pageSizeBytes: Number(pageMatch[1]),
    swapins: Number(swapins[1]),
    swapouts: Number(swapouts[1]),
    pageouts: Number(pageouts[1]),
    compressorOccupiedPages: compressor ? Number(compressor[1]) : 0,
  }
}

function parseSwapSizeBytes(value, unit) {
  const bytes = Number(value) * (SWAP_UNIT_BYTES[unit.toUpperCase()] || 0)
  if (!Number.isFinite(bytes) || bytes < 0) throw new Error(`invalid swap size ${value}${unit}`)
  return Math.round(bytes)
}

function parseMacOsSwapUsage(text) {
  const match = String(text || '').match(
    /total\s*=\s*([0-9.]+)([KMGT])\s+used\s*=\s*([0-9.]+)([KMGT])\s+free\s*=\s*([0-9.]+)([KMGT])/i
  )
  if (!match) throw new Error('sysctl vm.swapusage did not report total/used/free swap')
  return {
    totalBytes: parseSwapSizeBytes(match[1], match[2]),
    usedBytes: parseSwapSizeBytes(match[3], match[4]),
    freeBytes: parseSwapSizeBytes(match[5], match[6]),
  }
}

function sleepSyncMs(ms) {
  if (ms <= 0) return
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Math.floor(ms))
}

function collectMacOsSwapActivity({
  sampleMs = 500,
  totalMemoryBytes = os.totalmem(),
  exec = execFileSync,
  sleep = sleepSyncMs,
} = {}) {
  try {
    const t1 = Date.now()
    const s1 = parseMacOsVmStat(exec('/usr/bin/vm_stat', [], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }))
    sleep(sampleMs)
    const t2 = Date.now()
    const s2 = parseMacOsVmStat(exec('/usr/bin/vm_stat', [], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }))
    const swap = parseMacOsSwapUsage(
      exec('/usr/sbin/sysctl', ['-n', 'vm.swapusage'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] })
    )
    const elapsedSec = Math.max(0.05, (t2 - t1) / 1000)
    const swapPages = Math.max(0, s2.swapins - s1.swapins) + Math.max(0, s2.swapouts - s1.swapouts)
    const pageoutPages = Math.max(0, s2.pageouts - s1.pageouts)
    return {
      reliable: true,
      swapRateMiBPerSec: (swapPages * s2.pageSizeBytes) / MIB / elapsedSec,
      pageoutRateMiBPerSec: (pageoutPages * s2.pageSizeBytes) / MIB / elapsedSec,
      swapUsedBytes: swap.usedBytes,
      swapTotalBytes: swap.totalBytes,
      swapFreeBytes: swap.freeBytes,
      compressorFraction:
        totalMemoryBytes > 0 ? (s2.compressorOccupiedPages * s2.pageSizeBytes) / totalMemoryBytes : 0,
      error: '',
    }
  } catch (error) {
    return {
      reliable: false,
      swapRateMiBPerSec: 0,
      pageoutRateMiBPerSec: 0,
      swapUsedBytes: 0,
      swapTotalBytes: 0,
      swapFreeBytes: 0,
      compressorFraction: 0,
      error: `macOS swap-activity collection failed: ${error.message}`,
    }
  }
}

function collectSwapActivity(platform = process.platform, totalMemoryBytes = os.totalmem()) {
  if (platform === 'darwin') return collectMacOsSwapActivity({ totalMemoryBytes })
  return {
    reliable: false,
    swapRateMiBPerSec: 0,
    pageoutRateMiBPerSec: 0,
    swapUsedBytes: 0,
    swapTotalBytes: 0,
    swapFreeBytes: 0,
    compressorFraction: 0,
    error: '',
  }
}

function memoryThresholdBytes(totalMemoryBytes, minimumGiB, minimumFraction) {
  return Math.max(minimumGiB * GIB, totalMemoryBytes * minimumFraction)
}

function round3(value) {
  return Math.round(value * 1000) / 1000
}

function assessSwapCapacity(state, options) {
  const maxSwapRateMiBPerSec = Number.isFinite(options.maxSwapRateMiBPerSec)
    ? options.maxSwapRateMiBPerSec
    : DEFAULT_MAX_SWAP_RATE_MIB_S
  const swap = state.swap || null
  const swapRate = swap ? Number(swap.swapRateMiBPerSec) : Number(state.swapRateMiBPerSec)
  const pageoutRate = swap ? Number(swap.pageoutRateMiBPerSec) : Number(state.pageoutRateMiBPerSec || 0)
  const swapTotalBytes = swap ? Number(swap.swapTotalBytes || 0) : Number(state.swapTotalBytes || 0)
  const swapUsedBytes = swap ? Number(swap.swapUsedBytes || 0) : Number(state.swapUsedBytes || 0)
  const swapFreeBytes = swap ? Number(swap.swapFreeBytes || 0) : Number(state.swapFreeBytes || 0)
  const reliable = Boolean(
    (swap ? swap.reliable !== false : state.swapReliable === true || Number.isFinite(swapRate)) &&
      Number.isFinite(swapRate) &&
      swapRate >= 0
  )
  const validPageout = Number.isFinite(pageoutRate) && pageoutRate >= 0 ? pageoutRate : 0
  const nearExhaustion =
    swapTotalBytes >= 4 * GIB &&
    swapFreeBytes < DEFAULT_SWAP_EXHAUSTION_FREE_GIB * GIB &&
    swapUsedBytes / swapTotalBytes >= 0.9 &&
    swapRate >= DEFAULT_SWAP_EXHAUSTION_MIN_RATE_MIB_S
  const thrashing =
    reliable && (swapRate >= maxSwapRateMiBPerSec || validPageout >= maxSwapRateMiBPerSec || nearExhaustion)
  return {
    reliable,
    status: reliable ? (thrashing ? 'thrashing' : 'safe') : 'unavailable',
    swapRateMiBPerSec: reliable ? round3(swapRate) : 0,
    pageoutRateMiBPerSec: reliable ? round3(validPageout) : 0,
    swapUsedGiB: round3(swapUsedBytes / GIB),
    swapTotalGiB: round3(swapTotalBytes / GIB),
    swapFreeGiB: round3(swapFreeBytes / GIB),
    maxSwapRateMiBPerSec,
  }
}

function assessMemoryCapacity(state, options) {
  const minimumGiB = Number.isFinite(options.minAvailableMemoryGiB)
    ? options.minAvailableMemoryGiB
    : DEFAULT_MIN_AVAILABLE_GIB
  const minimumFraction = Number.isFinite(options.minAvailableMemoryFraction)
    ? options.minAvailableMemoryFraction
    : DEFAULT_MIN_AVAILABLE_FRACTION
  const thresholdBytes = memoryThresholdBytes(
    state.totalMemoryBytes,
    minimumGiB,
    minimumFraction
  )
  const available = state.availableMemoryBytes
  const validAvailable = Number.isFinite(available) && available >= 0
  const reliable = state.availableMemoryReliable === true && validAvailable
  const swap = assessSwapCapacity(state, options)
  return {
    reliable,
    status: reliable ? (available < thresholdBytes ? 'pressured' : 'safe') : 'unavailable',
    availableMemoryBytes: validAvailable ? available : 0,
    availableMemoryGiB: validAvailable ? round3(available / GIB) : 0,
    availableFraction:
      validAvailable && state.totalMemoryBytes > 0 ? round3(available / state.totalMemoryBytes) : 0,
    provenance: state.availableMemoryProvenance || 'unavailable',
    thresholdBytes: Math.round(thresholdBytes),
    thresholdGiB: round3(thresholdBytes / GIB),
    minimumGiB,
    minimumFraction,
    swap,
  }
}

module.exports = {
  DEFAULT_MAX_SWAP_RATE_MIB_S,
  DEFAULT_MIN_AVAILABLE_FRACTION,
  DEFAULT_MIN_AVAILABLE_GIB,
  GIB,
  assessMemoryCapacity,
  collectAvailableMemory,
  collectMacOsSwapActivity,
  collectSwapActivity,
  memoryThresholdBytes,
  parseLinuxAvailableMemory,
  parseMacOsAvailableMemory,
  parseMacOsSwapUsage,
  parseMacOsVmStat,
}
