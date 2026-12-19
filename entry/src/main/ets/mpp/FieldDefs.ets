import { Bytes } from './Binary';
import { Props, Var2Data } from './Blocks';
import { Decode, DurationValue } from './Decode';

/**
 * 字段映射与字段解码（移植自 mpp-reader-ruby 的 field_map / field_reader，
 * 字段编号表来源于 MPXJ）。
 *
 * 字段映射定义存放在项目 Props 中，每项 28 字节：
 * mask u32@0、FixedData 偏移 u16@4、字段类型 u32@12、类别 u16@20。
 */

export class FieldType {
  dataType: string = '';
  unitsField: string = '';

  constructor(dataType: string, unitsField: string) {
    this.dataType = dataType;
    this.unitsField = unitsField;
  }
}

/** 解码后的字段值（用 kind 区分类型，规避 ArkTS 联合类型限制）。 */
export class FieldValue {
  kind: string = '';
  num: number = 0;
  str: string = '';
  units: string = '';

  constructor(kind: string, num: number, str: string, units: string) {
    this.kind = kind;
    this.num = num;
    this.str = str;
    this.units = units;
  }

  static number(value: number): FieldValue {
    return new FieldValue('number', value, '', '');
  }

  static date(value: number): FieldValue {
    return new FieldValue('date', value, '', '');
  }

  static duration(value: number, units: string): FieldValue {
    return new FieldValue('duration', value, '', units);
  }

  static units(value: string): FieldValue {
    return new FieldValue('units', 0, '', value);
  }

  static text(value: string): FieldValue {
    return new FieldValue('string', 0, value, '');
  }

  static bool(value: boolean): FieldValue {
    return new FieldValue('bool', value ? 1 : 0, '', '');
  }
}

export class FieldItem {
  location: string = '';
  dataBlock: number = 0;
  fixedOffset: number = -1;
  varKey: number = 0;
  dataType: string = '';
  unitsField: string = '';
}

/** 每个数据类型在定长记录中占用的字节数（MPXJ FieldMap#getFixedDataFieldSize）。 */
class FixedSizes {
  static readonly MAP: Map<string, number> = new Map<string, number>([
    ['date', 4], ['integer', 4], ['duration', 4],
    ['time_units', 2], ['constraint', 2], ['priority', 2], ['percentage', 2],
    ['task_type', 2], ['accrue', 2], ['short', 2], ['boolean', 2], ['delay', 2],
    ['workgroup', 2], ['rate_units', 2], ['earned_value_method', 2],
    ['resource_request_type', 2], ['currency', 8], ['units', 8], ['rate', 8],
    ['work', 8], ['work_units', 1], ['guid', 16]
  ]);

  static of(dataType: string): number {
    const size = FixedSizes.MAP.get(dataType);
    return size === undefined ? 0 : size;
  }
}

/** 任务 / 资源 / 分配字段编号表（仅收录读取所需字段）。 */
export class FieldTables {
  static readonly TASK_BASE: number = 0x0B400000;
  static readonly RESOURCE_BASE: number = 0x0C400000;
  static readonly ASSIGNMENT_BASE: number = 0x0F400000;

  static taskFields(): Map<number, string> {
    const map = new Map<number, string>();
    map.set(14, 'name');
    map.set(15, 'notes');
    map.set(17, 'constraint_type');
    map.set(18, 'constraint_date');
    map.set(23, 'id');
    map.set(29, 'scheduled_duration');
    map.set(32, 'percent_complete');
    map.set(35, 'scheduled_start');
    map.set(36, 'scheduled_finish');
    map.set(85, 'outline_level');
    map.set(86, 'unique_id');
    map.set(94, 'notes');
    map.set(152, 'duration_units');
    map.set(181, 'actual_duration_units');
    map.set(249, 'outline_level');
    map.set(1283, 'start');
    map.set(1284, 'finish');
    map.set(1288, 'manual_duration');
    map.set(1289, 'manual_duration_units');
    map.set(1338, 'scheduled_start');
    map.set(1339, 'scheduled_finish');
    map.set(1340, 'scheduled_duration');
    return map;
  }

  static taskTypes(): Map<string, FieldType> {
    const map = new Map<string, FieldType>();
    map.set('name', new FieldType('string', ''));
    map.set('notes', new FieldType('notes', ''));
    map.set('constraint_type', new FieldType('constraint', ''));
    map.set('constraint_date', new FieldType('date', ''));
    map.set('id', new FieldType('integer', ''));
    map.set('scheduled_duration', new FieldType('duration', 'actual_duration_units'));
    map.set('percent_complete', new FieldType('percentage', ''));
    map.set('scheduled_start', new FieldType('date', ''));
    map.set('scheduled_finish', new FieldType('date', ''));
    map.set('outline_level', new FieldType('short', ''));
    map.set('unique_id', new FieldType('integer', ''));
    map.set('duration_units', new FieldType('time_units', ''));
    map.set('actual_duration_units', new FieldType('time_units', ''));
    map.set('start', new FieldType('date', ''));
    map.set('finish', new FieldType('date', ''));
    map.set('manual_duration', new FieldType('duration', 'manual_duration_units'));
    map.set('manual_duration_units', new FieldType('time_units', ''));
    return map;
  }

  static resourceFields(): Map<number, string> {
    const map = new Map<number, string>();
    map.set(0, 'id');
    map.set(1, 'name');
    map.set(20, 'notes');
    map.set(27, 'unique_id');
    map.set(28, 'notes');
    return map;
  }

  static resourceTypes(): Map<string, FieldType> {
    const map = new Map<string, FieldType>();
    map.set('id', new FieldType('integer', ''));
    map.set('name', new FieldType('string', ''));
    map.set('notes', new FieldType('notes', ''));
    map.set('unique_id', new FieldType('integer', ''));
    return map;
  }

  static assignmentFields(): Map<number, string> {
    const map = new Map<number, string>();
    map.set(0, 'unique_id');
    map.set(1, 'task_unique_id');
    map.set(2, 'resource_unique_id');
    map.set(7, 'assignment_units');
    map.set(8, 'work');
    map.set(20, 'start');
    map.set(21, 'finish');
    map.set(71, 'notes');
    return map;
  }

  static assignmentTypes(): Map<string, FieldType> {
    const map = new Map<string, FieldType>();
    map.set('unique_id', new FieldType('integer', ''));
    map.set('task_unique_id', new FieldType('integer', ''));
    map.set('resource_unique_id', new FieldType('integer', ''));
    map.set('assignment_units', new FieldType('units', ''));
    map.set('work', new FieldType('work', ''));
    map.set('start', new FieldType('date', ''));
    map.set('finish', new FieldType('date', ''));
    map.set('notes', new FieldType('notes', ''));
    return map;
  }
}

/** 解析一个实体的字段映射。 */
export class FieldMap {
  private map: Map<string, FieldItem> = new Map<string, FieldItem>();
  private maxFixedSizes: Map<number, number> = new Map<number, number>();

  constructor(data: Uint8Array, base: number, fields: Map<number, string>, types: Map<string, FieldType>) {
    let lastOffset = 0;
    let dataBlock = 0;
    let pos = 0;
    while (pos + 28 <= data.length) {
      const typeValue = Bytes.u32(data, pos + 12);
      const fixedOffset = Bytes.u16(data, pos + 4);
      const category = Bytes.u16(data, pos + 20);
      pos += 28;

      if ((typeValue & 0xFFFF0000) !== base) {
        continue;
      }
      const field = fields.get(typeValue & 0xFFFF);
      if (field === undefined) {
        continue;
      }
      const varKey = typeValue & 0xFFFF;

      const item = new FieldItem();
      if (category === 0x0B || category === 0x64) {
        item.location = 'meta';
      } else if (fixedOffset !== 0xFFFF) {
        if (fixedOffset < lastOffset) {
          dataBlock += 1;
        }
        lastOffset = fixedOffset;
        item.location = 'fixed';
        item.dataBlock = dataBlock;
        item.fixedOffset = fixedOffset;
      } else if (varKey !== 0) {
        item.location = 'var';
        item.varKey = varKey;
      } else {
        continue;
      }

      const type = types.get(field);
      if (type !== undefined) {
        item.dataType = type.dataType;
        item.unitsField = type.unitsField;
      }
      if (item.location === 'fixed') {
        const end = item.fixedOffset + FixedSizes.of(item.dataType);
        const current = this.maxFixedSizes.get(item.dataBlock);
        if (current === undefined || end > current) {
          this.maxFixedSizes.set(item.dataBlock, end);
        }
      }
      this.map.set(field, item);
    }
  }

  get(field: string): FieldItem | null {
    const item = this.map.get(field);
    return item === undefined ? null : item;
  }

  maxFixedDataSize(block: number): number {
    const size = this.maxFixedSizes.get(block);
    return size === undefined ? 0 : size;
  }
}

/** 单字段解码器。 */
export class FieldReader {
  private minutesPerDay: number = 480;
  private minutesPerWeek: number = 2400;
  private daysPerMonth: number = 20;
  private rtf: RtfDecoder;

  constructor(props: Props, rtf: RtfDecoder) {
    this.rtf = rtf;
    const mpd = props.int(37748765);
    const mpw = props.int(37748766);
    const dpm = props.short(37753743);
    this.minutesPerDay = mpd > 0 ? mpd : 480;
    this.minutesPerWeek = mpw > 0 ? mpw : 2400;
    this.daysPerMonth = dpm > 0 ? dpm : 20;
  }

  adjustedDuration(value: number, units: string): DurationValue {
    return Decode.adjustDuration(value, units, this.minutesPerDay, this.minutesPerWeek, this.daysPerMonth);
  }

  read(map: FieldMap, field: string, uniqueId: number,
    fixedRecords: Array<Uint8Array | null>, varData: Var2Data): FieldValue | null {
    const item = map.get(field);
    if (item === null) {
      return null;
    }
    if (item.location === 'fixed') {
      const record = item.dataBlock < fixedRecords.length ? fixedRecords[item.dataBlock] : null;
      if (record === null || item.fixedOffset >= record.length) {
        return null;
      }
      return this.readFixed(map, item, record, uniqueId, fixedRecords, varData);
    }
    if (item.location === 'var') {
      return this.readVar(map, item, uniqueId, fixedRecords, varData);
    }
    return null;
  }

  private readFixed(map: FieldMap, item: FieldItem, record: Uint8Array, uniqueId: number,
    fixedRecords: Array<Uint8Array | null>, varData: Var2Data): FieldValue | null {
    const offset = item.fixedOffset;
    switch (item.dataType) {
      case 'date':
        return FieldValue.date(Decode.timestamp(record, offset));
      case 'integer':
        return FieldValue.number(Bytes.i32(record, offset));
      case 'duration': {
        const units = this.unitsOf(map, item, uniqueId, fixedRecords, varData);
        const value = Bytes.i32(record, offset);
        if (value === -1) {
          return null;
        }
        const d = this.adjustedDuration(value, units);
        return FieldValue.duration(d.value, d.units);
      }
      case 'time_units':
        return FieldValue.units(Decode.durationUnits(Bytes.u16(record, offset)));
      case 'percentage': {
        const value = Bytes.u16(record, offset);
        return value <= 100 ? FieldValue.number(value) : null;
      }
      case 'short':
      case 'constraint':
      case 'priority':
      case 'task_type':
        return FieldValue.number(Bytes.u16(record, offset));
      case 'boolean':
        return FieldValue.bool(Bytes.u16(record, offset) !== 0);
      case 'currency':
      case 'units': {
        const d = Bytes.f64(record, offset);
        return FieldValue.number(Math.abs(d) >= 0.1 ? d / 100 : 0);
      }
      case 'work': {
        const d = Bytes.f64(record, offset);
        return FieldValue.duration(Math.abs(d) >= 1000 ? d / 60000 : 0, 'hours');
      }
      default:
        return null;
    }
  }

  private readVar(map: FieldMap, item: FieldItem, uniqueId: number,
    fixedRecords: Array<Uint8Array | null>, varData: Var2Data): FieldValue | null {
    const key = item.varKey;
    switch (item.dataType) {
      case 'string':
        return FieldValue.text(varData.string(uniqueId, key));
      case 'notes':
        return FieldValue.text(this.rtf.toPlainText(varData.byteString(uniqueId, key)));
      case 'date': {
        const bytes = varData.bytes(uniqueId, key);
        return bytes === null ? null : FieldValue.date(Decode.timestamp(bytes, 0));
      }
      case 'integer': {
        const bytes = varData.bytes(uniqueId, key);
        return bytes === null ? null : FieldValue.number(Bytes.i32(bytes, 0));
      }
      case 'numeric': {
        const bytes = varData.bytes(uniqueId, key);
        return bytes === null ? null : FieldValue.number(Bytes.f64(bytes, 0));
      }
      case 'currency': {
        const bytes = varData.bytes(uniqueId, key);
        if (bytes === null) {
          return null;
        }
        const d = Bytes.f64(bytes, 0);
        return Math.abs(d) >= 0.1 ? FieldValue.number(d / 100) : null;
      }
      case 'work': {
        const bytes = varData.bytes(uniqueId, key);
        if (bytes === null) {
          return null;
        }
        const d = Bytes.f64(bytes, 0);
        return FieldValue.duration(Math.abs(d) < 1000 ? 0 : d / 60000, 'hours');
      }
      case 'duration': {
        const units = this.unitsOf(map, item, uniqueId, fixedRecords, varData);
        const bytes = varData.bytes(uniqueId, key);
        if (bytes === null) {
          return null;
        }
        const d = this.adjustedDuration(Bytes.i32(bytes, 0), units);
        return FieldValue.duration(d.value, d.units);
      }
      case 'percentage':
      case 'short': {
        const bytes = varData.bytes(uniqueId, key);
        return bytes === null ? null : FieldValue.number(Bytes.u16(bytes, 0));
      }
      case 'boolean': {
        const bytes = varData.bytes(uniqueId, key);
        return bytes === null ? null : FieldValue.bool(Bytes.u16(bytes, 0) !== 0);
      }
      default:
        return null;
    }
  }

  private unitsOf(map: FieldMap, item: FieldItem, uniqueId: number,
    fixedRecords: Array<Uint8Array | null>, varData: Var2Data): string {
    if (item.unitsField === '') {
      return 'days';
    }
    const value = this.read(map, item.unitsField, uniqueId, fixedRecords, varData);
    if (value !== null && value.kind === 'units') {
      return value.units;
    }
    return 'days';
  }
}

/** 供 FieldReader 使用的 RTF 解码接口。 */
export interface RtfDecoder {
  toPlainText(raw: string): string;
}
