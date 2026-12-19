/**
 * MS Project 二进制值解码（移植自 mpp-reader-ruby 的 Decode 模块 / MPXJ MPPUtility）。
 *
 * 纪元为 1983-12-31；日期是自纪元起的天数（u16）；时刻与工期以 0.1 分钟为单位；
 * 时间戳由 u16 时刻（6 秒单位）+ u16 天数组合而成。
 */

/** 工期：数值 + 单位（天/小时/周…）。 */
export class DurationValue {
  value: number = 0;
  units: string = 'days';

  constructor(value: number, units: string) {
    this.value = value;
    this.units = units;
  }
}

const EPOCH_MS: number = Date.UTC(1983, 11, 31);
const DAY_MS: number = 86400000;

/** 0.1 分钟换算到各单位所需的除数（MS Project 默认：8 小时/天、40 小时/周、20 天/月）。 */
const TENTHS_PER_UNIT: Map<string, number> = new Map<string, number>([
  ['minutes', 10],
  ['elapsed_minutes', 10],
  ['hours', 600],
  ['elapsed_hours', 600],
  ['days', 4800],
  ['elapsed_days', 14400],
  ['weeks', 24000],
  ['elapsed_weeks', 100800],
  ['months', 96000],
  ['elapsed_months', 432000]
]);

const DURATION_UNITS: Map<number, string> = new Map<number, string>([
  [3, 'minutes'],
  [4, 'elapsed_minutes'],
  [5, 'hours'],
  [6, 'elapsed_hours'],
  [7, 'days'],
  [8, 'elapsed_days'],
  [9, 'weeks'],
  [10, 'elapsed_weeks'],
  [11, 'months'],
  [12, 'elapsed_months'],
  [19, 'percent'],
  [20, 'elapsed_percent']
]);

const CONSTRAINT_TYPES: Map<number, string> = new Map<number, string>([
  [0, '越早越好'],
  [1, '越晚越好'],
  [2, '必须开始于'],
  [3, '必须完成于'],
  [4, '不早于开始'],
  [5, '不晚于开始'],
  [6, '不早于完成'],
  [7, '不晚于完成']
]);

export class Decode {
  /** u16 天数 → 毫秒时间戳；0xFFFF 表示无效。 */
  static dateFromDays(b: Uint8Array, offset: number): number {
    const days = Decode.readU16(b, offset);
    if (days < 0 || days === 0xFFFF) {
      return -1;
    }
    return EPOCH_MS + days * DAY_MS;
  }

  /** 时间戳：u16 时刻（6 秒）+ u16 天数。 */
  static timestamp(b: Uint8Array, offset: number): number {
    const days = Decode.readU16(b, offset + 2);
    if (days <= 1 || days === 0xFFFF) {
      return -1;
    }
    let time = Decode.readU16(b, offset);
    if (time === 0xFFFF) {
      time = 0;
    }
    const seconds = time * 6;
    // 很小的天数在 MS Project 中显示为 NA；用秒是否能被 60 整除来区分（MPXJ 启发式）。
    if (days < 100 && (seconds % 60) !== 0) {
      return -1;
    }
    return EPOCH_MS + days * DAY_MS + seconds * 1000;
  }

  /** 时长单位编码 → 单位名称。 */
  static durationUnits(code: number): string {
    const c = code & 0x1F;
    if (c === 21) {
      return 'days';
    }
    const unit = DURATION_UNITS.get(c);
    return unit === undefined ? 'days' : unit;
  }

  /** 按项目配置的每日/每周工作分钟数换算工期（value 为 0.1 分钟）。 */
  static adjustDuration(value: number, units: string, minutesPerDay: number,
    minutesPerWeek: number, daysPerMonth: number): DurationValue {
    let tenthsPerUnit = 0;
    if (units === 'days') {
      tenthsPerUnit = minutesPerDay * 10;
    } else if (units === 'weeks') {
      tenthsPerUnit = minutesPerWeek * 10;
    } else if (units === 'months') {
      tenthsPerUnit = minutesPerDay * daysPerMonth * 10;
    }
    if (tenthsPerUnit === 0) {
      const divisor = TENTHS_PER_UNIT.get(units);
      return new DurationValue(value / (divisor === undefined ? 1 : divisor), units);
    }
    return new DurationValue(value / tenthsPerUnit, units);
  }

  static constraintName(code: number): string {
    const name = CONSTRAINT_TYPES.get(code);
    return name === undefined ? '' : name;
  }

  /** 工期 → 中文可读文本。 */
  static formatDuration(value: number, units: string): string {
    if (units === '') {
      return '';
    }
    let label = '天';
    let elapsed = false;
    if (units === 'minutes' || units === 'elapsed_minutes') {
      label = '分钟';
    } else if (units === 'hours' || units === 'elapsed_hours') {
      label = '小时';
    } else if (units === 'days' || units === 'elapsed_days') {
      label = '天';
    } else if (units === 'weeks' || units === 'elapsed_weeks') {
      label = '周';
    } else if (units === 'months' || units === 'elapsed_months') {
      label = '月';
    } else if (units === 'percent' || units === 'elapsed_percent') {
      return Decode.round2(value) + '%';
    }
    if (units.indexOf('elapsed') === 0) {
      elapsed = true;
    }
    return (elapsed ? '历时 ' : '') + Decode.round2(value) + ' ' + label;
  }

  static round2(value: number): string {
    const v = Math.round(value * 100) / 100;
    if (Math.abs(v - Math.round(v)) < 0.001) {
      return String(Math.round(v));
    }
    return v.toFixed(2);
  }

  /** 毫秒 → yyyy-MM-dd（UTC，避免时区偏移）。 */
  static formatDate(ms: number): string {
    if (ms < 0) {
      return '—';
    }
    const d = new Date(ms);
    return d.getUTCFullYear() + '-' + Decode.pad2(d.getUTCMonth() + 1) + '-' + Decode.pad2(d.getUTCDate());
  }

  /** 毫秒 → yyyy-MM-dd HH:mm。 */
  static formatDateTime(ms: number): string {
    if (ms < 0) {
      return '—';
    }
    const d = new Date(ms);
    return Decode.formatDate(ms) + ' ' + Decode.pad2(d.getUTCHours()) + ':' + Decode.pad2(d.getUTCMinutes());
  }

  static pad2(n: number): string {
    return n < 10 ? '0' + n : String(n);
  }

  private static readU16(b: Uint8Array, o: number): number {
    if (o < 0 || o + 2 > b.length) {
      return -1;
    }
    return b[o] | (b[o + 1] << 8);
  }
}
