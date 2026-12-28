import type { Flow } from '../../domain/Dashboard'
import type { UsageDay } from '../../domain/Usage'

export class UsageBin {
  day: string
  down: number = 0
  up: number = 0
  known: boolean = false

  constructor(day: string) {
    this.day = day
  }

  total(): number {
    return this.down + this.up
  }
}

export class UsageWindow {
  bins: UsageBin[] = []
  first: string = ''
  start: string = ''
  end: string = ''
  down: number = 0
  up: number = 0
  direct: number = 0
  proxy: number = 0
  unknown: number = 0
  known: number = 0
  peak: number = 0
  earlier: boolean = false
  later: boolean = false
}

export function localDay(date: Date): string {
  return date.getFullYear() + '-' + (date.getMonth() + 1).toString().padStart(2, '0') + '-' +
    date.getDate().toString().padStart(2, '0')
}

export function dayAt(day: string): Date {
  const parts = day.split('-')
  return new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]), 12)
}

function periodStart(day: string, period: number): Date {
  const date = dayAt(day)
  if (period === 1) date.setDate(date.getDate() - (date.getDay() + 6) % 7)
  if (period === 2) date.setDate(1)
  return date
}

export function shiftDay(day: string, period: number, step: number): string {
  const date = periodStart(day, period)
  if (period === 2) date.setMonth(date.getMonth() + step)
  else date.setDate(date.getDate() + step * (period === 1 ? 7 : 1))
  return localDay(date)
}

export function usageWindow(rows: UsageDay[], anchor: string, period: number, today: string): UsageWindow {
  const result = new UsageWindow()
  const date = periodStart(anchor > today ? today : anchor, period)
  result.start = localDay(date)
  // Keep the previous period available even on a fresh install. Missing days stay unknown.
  result.first = shiftDay(today, period, -1)
  if (result.start < result.first) result.first = result.start
  const past = shiftDay(result.start, period, 1)
  result.later = past <= today
  const days = new Map<string, UsageDay>()
  for (const row of rows) {
    if (row.day > today || !Number.isFinite(row.down) || !Number.isFinite(row.up) || row.down < 0 || row.up < 0) continue
    if (row.day < result.first) result.first = row.day
    if (row.day >= result.start && row.day < past) days.set(row.day, row)
  }
  result.earlier = result.first < result.start
  for (let day = result.start; day < past && day <= today; day = localDay(date)) {
    const bin = new UsageBin(day)
    const row = days.get(day)
    if (row) {
      bin.known = true
      bin.down = row.down
      bin.up = row.up
      result.down += row.down
      result.up += row.up
      const direct = row.direct ?? 0
      const proxy = row.proxy ?? 0
      if (Number.isSafeInteger(direct) && Number.isSafeInteger(proxy) && direct >= 0 && proxy >= 0 &&
        direct + proxy <= bin.total()) {
        result.direct += direct
        result.proxy += proxy
      }
      result.known++
      result.peak = Math.max(result.peak, bin.total())
    }
    result.end = day
    result.bins.push(bin)
    date.setDate(date.getDate() + 1)
  }
  result.unknown = result.up + result.down - result.direct - result.proxy
  return result
}

export class TrafficRank {
  name: string = ''
  total: number = 0
}

export function rankTraffic(rows: Flow[], field: number): TrafficRank[] {
  const totals = new Map<string, TrafficRank>()
  const seen = new Set<string>()
  for (const row of rows) {
    if (row.limited || !row.id || seen.has(row.id)) continue
    const name = field === 0 ? row.host.toLowerCase() : field === 1 ? row.ip : row.exit || ''
    const size = row.upload + row.download
    if (!name || !Number.isSafeInteger(size) || size <= 0) continue
    seen.add(row.id)
    const item = totals.get(name) || new TrafficRank()
    item.name = name
    item.total += size
    totals.set(name, item)
  }
  return Array.from(totals.values()).sort((a: TrafficRank, b: TrafficRank) => b.total - a.total).slice(0, 10)
}
