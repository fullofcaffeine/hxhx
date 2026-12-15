#!/usr/bin/env node
/** Verify available-memory parsing and reviewed reserve calculations. */

'use strict'

const assert = require('assert')
const {
  GIB,
  assessMemoryCapacity,
  memoryThresholdBytes,
  parseLinuxAvailableMemory,
  parseMacOsAvailableMemory,
  parseMacOsSwapUsage,
  parseMacOsVmStat,
} = require('../hxhx/local-memory-capacity.js')

assert.strictEqual(
  parseMacOsAvailableMemory('System-wide memory free percentage: 42%\n', 32 * GIB),
  Math.round(13.44 * GIB)
)
assert.throws(() => parseMacOsAvailableMemory('no percentage here', 32 * GIB))
assert.strictEqual(
  parseLinuxAvailableMemory('MemTotal:       16000000 kB\nMemAvailable:    6291456 kB\n'),
  6 * GIB
)
assert.throws(() => parseLinuxAvailableMemory('MemFree: 10 kB\n'))

assert.strictEqual(memoryThresholdBytes(16 * GIB, 4, 0.1), 4 * GIB)
assert.strictEqual(memoryThresholdBytes(64 * GIB, 4, 0.1), 6.4 * GIB)

const safe = assessMemoryCapacity(
  {
    totalMemoryBytes: 32 * GIB,
    availableMemoryBytes: 8 * GIB,
    availableMemoryProvenance: 'fixture',
    availableMemoryReliable: true,
  },
  { minAvailableMemoryGiB: 4, minAvailableMemoryFraction: 0.1 }
)
assert.strictEqual(safe.status, 'safe')
assert.strictEqual(safe.thresholdGiB, 4)

const pressured = assessMemoryCapacity(
  {
    totalMemoryBytes: 64 * GIB,
    availableMemoryBytes: 6 * GIB,
    availableMemoryProvenance: 'fixture',
    availableMemoryReliable: true,
  },
  { minAvailableMemoryGiB: 4, minAvailableMemoryFraction: 0.1 }
)
assert.strictEqual(pressured.status, 'pressured')
assert.strictEqual(pressured.thresholdGiB, 6.4)

const unavailable = assessMemoryCapacity(
  {
    totalMemoryBytes: 32 * GIB,
    availableMemoryBytes: 100 * 1024 * 1024,
    availableMemoryProvenance: 'node_raw_free_fallback',
    availableMemoryReliable: false,
  },
  { minAvailableMemoryGiB: 4, minAvailableMemoryFraction: 0.1 }
)
assert.strictEqual(unavailable.status, 'unavailable')

const vmStat = parseMacOsVmStat(
  'Mach Virtual Memory Statistics: (page size of 16384 bytes)\n' +
    'Pages occupied by compressor: 754031.\n' +
    'Pageouts: 42809566.\n' +
    'Swapins: 12249107196.\n' +
    'Swapouts: 12484516270.\n'
)
assert.strictEqual(vmStat.pageSizeBytes, 16384)
assert.strictEqual(vmStat.swapins, 12249107196)
assert.strictEqual(vmStat.swapouts, 12484516270)
assert.strictEqual(vmStat.pageouts, 42809566)

const swapUsage = parseMacOsSwapUsage('total = 33792.00M  used = 32261.81M  free = 1530.19M  (encrypted)\n')
assert.strictEqual(swapUsage.totalBytes, 33792 * 1024 * 1024)
assert.ok(swapUsage.freeBytes < 2 * GIB)

const thrashingWithSafePressure = assessMemoryCapacity(
  {
    totalMemoryBytes: 32 * GIB,
    availableMemoryBytes: 11.2 * GIB,
    availableMemoryProvenance: 'macos_memory_pressure',
    availableMemoryReliable: true,
    swap: {
      reliable: true,
      swapRateMiBPerSec: 220,
      pageoutRateMiBPerSec: 40,
      swapTotalBytes: 32 * GIB,
      swapUsedBytes: 31 * GIB,
      swapFreeBytes: 1 * GIB,
    },
  },
  { minAvailableMemoryGiB: 4, minAvailableMemoryFraction: 0.1 }
)
assert.strictEqual(thrashingWithSafePressure.status, 'safe')
assert.strictEqual(thrashingWithSafePressure.swap.status, 'thrashing')

console.log('LOCAL_MEMORY_CAPACITY_FIXTURE:PASS')
