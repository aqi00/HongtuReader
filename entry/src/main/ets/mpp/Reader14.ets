import { Bytes, CompoundFile, CompObjInfo } from './Binary';
import { FixedData, FixedMeta, Props, Var2Data, VarMeta } from './Blocks';
import { Decode } from './Decode';
import { FieldMap, FieldReader, FieldTables, FieldValue } from './FieldDefs';
import { MppAssignment, MppProject, MppRelation, MppResource, MppTask } from './Model';
import { RtfText } from './RtfText';

/**
 * MPP14（Project 2010-2021 保存的 .mpp）读取器。
 *
 * 移植自 mpp-reader-ruby 的 Reader14（其又移植自 MPXJ MPP14Reader），
 * 项目数据位于复合文档的 "   114" 存储中。
 */
export class Reader14 {
  static readonly PROJECT_DIR: string = '   114';

  private cfbf: CompoundFile;
  private props: Props;
  private fieldReader: FieldReader;

  constructor(cfbf: CompoundFile, props: Props) {
    this.cfbf = cfbf;
    this.props = props;
    this.fieldReader = new FieldReader(props, new RtfText());
  }

  /** 读取全部任务，并建立父子层级。 */
  readTasks(): MppTask[] {
    const fieldMapData = this.fieldMapData(131092, 50331668);
    const fieldMap = new FieldMap(fieldMapData, FieldTables.TASK_BASE,
      FieldTables.taskFields(), FieldTables.taskTypes());

    const varMeta = new VarMeta(this.required('TBkndTask/VarMeta'));
    const varData = new Var2Data(varMeta, this.required('TBkndTask/Var2Data'));
    const fixedMeta = new FixedMeta(this.required('TBkndTask/FixedMeta'), 47);
    const fixedData = FixedData.fromMeta(fixedMeta, this.required('TBkndTask/FixedData'),
      fieldMap.maxFixedDataSize(0));
    const fixed2Meta = FixedMeta.withDerivedItemSize(this.required('TBkndTask/Fixed2Meta'),
      [92, 93, 94, 95, 96], fixedData.itemCount);
    const fixed2Data = FixedData.fromMeta(fixed2Meta, this.required('TBkndTask/Fixed2Data'), 0);

    const uidItem = fieldMap.get('unique_id');
    if (uidItem === null) {
      throw new Error('任务字段映射缺少 unique_id 定义');
    }
    const uidOffset = uidItem.fixedOffset;
    const maxSize = fieldMap.maxFixedDataSize(0);

    // unique_id → 记录下标（-1 表示已删除）
    const taskIndex = new Map<number, number>();
    for (let i = fixedMeta.itemCount - 1; i >= 3; i--) {
      const record = fixedData.item(i);
      const record2 = fixed2Data.item(i);
      if (record === null || record2 === null) {
        continue;
      }
      const metaRecord = fixedMeta.item(i);
      const flags = metaRecord === null ? 0 : Bytes.u32(metaRecord, 0);
      if ((flags & 0x02) !== 0) {
        // 已删除任务只保留 2 字节 unique id，占位以免后续重复记录被复活
        const uniqueId = Bytes.u16(record, 0);
        if (!taskIndex.has(uniqueId)) {
          taskIndex.set(uniqueId, -1);
        }
      } else if (record.length === 16) {
        const uniqueId = Bytes.u32(record, 0);
        if (!taskIndex.has(uniqueId)) {
          taskIndex.set(uniqueId, i);
        }
      } else if (maxSize === 0 || Math.floor(record.length * 100 / maxSize) > 75) {
        const uniqueId = Bytes.u32(record, uidOffset);
        if (!taskIndex.has(uniqueId)) {
          taskIndex.set(uniqueId, i);
        } else if (varMeta.has(uniqueId) && (flags & 0x04) === 0) {
          taskIndex.set(uniqueId, i);
        }
      }
    }

    const tasks: MppTask[] = [];
    const ids: number[] = [];
    taskIndex.forEach((index: number, uniqueId: number) => {
      ids.push(uniqueId);
    });
    ids.sort((a: number, b: number) => a - b);
    for (let i = 0; i < ids.length; i++) {
      const uniqueId = ids[i];
      const index = taskIndex.get(uniqueId);
      if (index === undefined || index < 0) {
        continue;
      }
      const record = fixedData.item(index);
      if (record === null || record.length === 16) {
        continue;
      }
      const records: Array<Uint8Array | null> = [];
      records.push(record);
      records.push(fixed2Data.item(index));
      tasks.push(this.buildTask(fieldMap, uniqueId, records,
        fixedMeta.item(index), fixed2Meta.item(index), varData));
    }

    tasks.sort((a: MppTask, b: MppTask) => a.id - b.id);
    Reader14.linkHierarchy(tasks);
    return tasks;
  }

  /** 读取资源。 */
  readResources(): MppResource[] {
    const fieldMapData = this.fieldMapData(131093, 50331669);
    const fieldMap = new FieldMap(fieldMapData, FieldTables.RESOURCE_BASE,
      FieldTables.resourceFields(), FieldTables.resourceTypes());

    const varMeta = new VarMeta(this.required('TBkndRsc/VarMeta'));
    const varData = new Var2Data(varMeta, this.required('TBkndRsc/Var2Data'));
    const fixedMeta = new FixedMeta(this.required('TBkndRsc/FixedMeta'), 37);
    const fixedData = FixedData.fromMeta(fixedMeta, this.required('TBkndRsc/FixedData'), 0);

    const uidItem = fieldMap.get('unique_id');
    if (uidItem === null) {
      throw new Error('资源字段映射缺少 unique_id 定义');
    }
    const uidOffset = uidItem.fixedOffset;
    const maxSize = fieldMap.maxFixedDataSize(0);

    const resourceIndex = new Map<number, number>();
    for (let i = 0; i < fixedData.itemCount; i++) {
      const record = fixedData.item(i);
      if (record === null || record.length < maxSize) {
        continue;
      }
      const uniqueId = Bytes.u16(record, uidOffset);
      if (!resourceIndex.has(uniqueId)) {
        resourceIndex.set(uniqueId, i);
      }
    }

    const resources: MppResource[] = [];
    const ids = varMeta.uniqueIds();
    for (let i = 0; i < ids.length; i++) {
      const uniqueId = ids[i];
      const index = resourceIndex.get(uniqueId);
      if (index === undefined) {
        continue;
      }
      const record = fixedData.item(index);
      const records: Array<Uint8Array | null> = [];
      records.push(record);
      const resource = new MppResource();
      resource.uniqueId = uniqueId;
      resource.id = this.numberValue(fieldMap, 'id', uniqueId, records, varData);
      resource.name = this.textValue(fieldMap, 'name', uniqueId, records, varData);
      resource.notes = this.textValue(fieldMap, 'notes', uniqueId, records, varData);
      resources.push(resource);
    }
    return resources;
  }

  /** 读取资源分配。 */
  readAssignments(taskUniqueIds: Set<number>): MppAssignment[] {
    const fieldMapData = this.fieldMapData(131095, 50331671);
    const fieldMap = new FieldMap(fieldMapData, FieldTables.ASSIGNMENT_BASE,
      FieldTables.assignmentFields(), FieldTables.assignmentTypes());

    const varMeta = new VarMeta(this.required('TBkndAssn/VarMeta'));
    const varData = new Var2Data(varMeta, this.required('TBkndAssn/Var2Data'));
    const fixedMeta = new FixedMeta(this.required('TBkndAssn/FixedMeta'), 34);
    const fixedData = FixedData.fixedSize(this.required('TBkndAssn/FixedData'), 110);
    const fixed2Data = FixedData.fixedSize(this.required('TBkndAssn/Fixed2Data'), 48);

    const uidItem = fieldMap.get('unique_id');
    if (uidItem === null) {
      throw new Error('分配字段映射缺少 unique_id 定义');
    }
    const uidOffset = uidItem.fixedOffset;
    const minSize = fieldMap.maxFixedDataSize(0);

    const assignments: MppAssignment[] = [];
    for (let i = 0; i < fixedMeta.itemCount; i++) {
      const meta = fixedMeta.item(i);
      if (meta === null || Bytes.u8(meta, 0) !== 0) {
        continue;
      }
      const index = fixedData.indexFromOffset(Bytes.u32(meta, 4));
      if (index < 0) {
        continue;
      }
      let record = fixedData.item(index);
      if (record === null) {
        continue;
      }
      if (record.length < minSize) {
        const padded = new Uint8Array(minSize);
        padded.set(record, 0);
        record = padded;
      }
      const uniqueId = Bytes.i32(record, uidOffset);
      if (!varMeta.has(uniqueId)) {
        continue;
      }
      const records: Array<Uint8Array | null> = [];
      records.push(record);
      records.push(fixed2Data.item(index));

      const taskUniqueId = this.numberValue(fieldMap, 'task_unique_id', uniqueId, records, varData);
      if (!taskUniqueIds.has(taskUniqueId)) {
        continue;
      }
      const assignment = new MppAssignment();
      assignment.uniqueId = uniqueId;
      assignment.taskUniqueId = taskUniqueId;
      assignment.resourceUniqueId = this.numberValue(fieldMap, 'resource_unique_id', uniqueId, records, varData);
      if (assignment.resourceUniqueId === -65535) {
        assignment.resourceUniqueId = -1;
      }
      assignment.units = this.numberValue(fieldMap, 'assignment_units', uniqueId, records, varData);
      const work = this.durationValue(fieldMap, 'work', uniqueId, records, varData);
      if (work !== null) {
        assignment.workValue = work.num;
        assignment.workUnits = work.units;
      }
      assignment.startMs = this.dateValue(fieldMap, 'start', uniqueId, records, varData);
      assignment.finishMs = this.dateValue(fieldMap, 'finish', uniqueId, records, varData);
      assignment.notes = this.textValue(fieldMap, 'notes', uniqueId, records, varData);
      assignments.push(assignment);
    }
    return assignments;
  }

  /** 读取前置任务关系（TBkndCons）。 */
  readRelations(tasks: MppTask[]): void {
    const metaStream = this.cfbf.stream(Reader14.PROJECT_DIR + '/TBkndCons/FixedMeta');
    if (metaStream === null) {
      return;
    }
    const fixedMeta = new FixedMeta(metaStream, 10);
    const fixedData = FixedData.metaOffsetsWithSize(fixedMeta,
      this.required('TBkndCons/FixedData'), 20);

    const byUid = new Map<number, MppTask>();
    for (let i = 0; i < tasks.length; i++) {
      byUid.set(tasks[i].uniqueId, tasks[i]);
    }

    const isProject15 = this.isProject15();
    const lagOffset = isProject15 ? 14 : 16;
    const lagUnitsOffset = isProject15 ? 18 : 14;
    const seen = new Set<string>();
    const count = Math.min(fixedMeta.headerItemCount, fixedMeta.itemCount);

    for (let i = 0; i < count; i++) {
      const meta = fixedMeta.item(i);
      if (meta === null || Bytes.u16(meta, 0) !== 0) {
        continue;
      }
      const dataIndex = fixedData.indexFromOffset(Bytes.u32(meta, 4));
      if (dataIndex < 0) {
        continue;
      }
      const record = fixedData.item(dataIndex);
      if (record === null || record.length < 14) {
        continue;
      }
      const predecessorUid = Bytes.u32(record, 4);
      const successorUid = Bytes.u32(record, 8);
      if (predecessorUid === 0 || successorUid === 0 || predecessorUid === successorUid) {
        continue;
      }
      const predecessor = byUid.get(predecessorUid);
      const successor = byUid.get(successorUid);
      if (predecessor === undefined || successor === undefined) {
        continue;
      }
      const typeCode = Bytes.u16(record, 12);
      const lag = Bytes.i32(record, lagOffset);
      const key = successorUid + '-' + predecessorUid + '-' + typeCode + '-' + lag;
      if (seen.has(key)) {
        continue;
      }
      seen.add(key);

      const relation = new MppRelation();
      relation.predecessorTaskId = predecessor.id;
      relation.type = Reader14.relationType(typeCode);
      if (lag !== 0) {
        const units = Decode.durationUnits(Bytes.u16(record, lagUnitsOffset));
        const duration = this.fieldReader.adjustedDuration(lag, units);
        relation.lagValue = duration.value;
        relation.lagUnits = duration.units;
      }
      successor.predecessors.push(relation);
    }
  }

  private buildTask(fieldMap: FieldMap, uniqueId: number, records: Array<Uint8Array | null>,
    metaRecord: Uint8Array | null, meta2Record: Uint8Array | null, varData: Var2Data): MppTask {
    const task = new MppTask();
    task.uniqueId = uniqueId;
    task.id = this.numberValue(fieldMap, 'id', uniqueId, records, varData);
    task.name = this.textValue(fieldMap, 'name', uniqueId, records, varData);
    task.startMs = this.dateValue(fieldMap, 'start', uniqueId, records, varData);
    task.finishMs = this.dateValue(fieldMap, 'finish', uniqueId, records, varData);
    let duration = this.durationValue(fieldMap, 'duration', uniqueId, records, varData);
    task.outlineLevel = this.numberValue(fieldMap, 'outline_level', uniqueId, records, varData);
    task.percentComplete = this.numberValue(fieldMap, 'percent_complete', uniqueId, records, varData);
    if (task.percentComplete < 0) {
      task.percentComplete = 0;
    }
    task.notes = this.textValue(fieldMap, 'notes', uniqueId, records, varData);
    task.milestone = Reader14.metaBit(metaRecord, 10, 0x02);
    task.active = Reader14.metaBit(meta2Record, 8, 0x40);
    task.manual = Reader14.metaBit(meta2Record, 8, 0x80);

    const constraintType = this.numberValue(fieldMap, 'constraint_type', uniqueId, records, varData);
    if (constraintType >= 0) {
      task.constraintName = Decode.constraintName(constraintType);
    }
    task.constraintDateMs = this.dateValue(fieldMap, 'constraint_date', uniqueId, records, varData);

    // MPP14 中 start/finish/duration 槽位保存的是手工排期值；
    // 自动排期任务的值在 scheduled_* 字段中。
    const scheduledStart = this.dateValue(fieldMap, 'scheduled_start', uniqueId, records, varData);
    const scheduledFinish = this.dateValue(fieldMap, 'scheduled_finish', uniqueId, records, varData);
    const scheduledDuration = this.durationValue(fieldMap, 'scheduled_duration', uniqueId, records, varData);
    const auto = !task.manual;
    if (task.startMs < 0 || (scheduledStart >= 0 && auto)) {
      task.startMs = scheduledStart >= 0 ? scheduledStart : task.startMs;
    }
    if (task.finishMs < 0 || (scheduledFinish >= 0 && auto)) {
      task.finishMs = scheduledFinish >= 0 ? scheduledFinish : task.finishMs;
    }
    if (duration === null || (scheduledDuration !== null && auto)) {
      duration = scheduledDuration !== null ? scheduledDuration : duration;
    }
    if (task.manual) {
      const manualDuration = this.durationValue(fieldMap, 'manual_duration', uniqueId, records, varData);
      if (manualDuration !== null) {
        duration = manualDuration;
      }
    }
    if (duration !== null) {
      task.durationValue = duration.num;
      task.durationUnits = duration.units;
    }
    return task;
  }

  private numberValue(fieldMap: FieldMap, field: string, uniqueId: number,
    records: Array<Uint8Array | null>, varData: Var2Data): number {
    const value = this.fieldReader.read(fieldMap, field, uniqueId, records, varData);
    if (value === null) {
      return -1;
    }
    if (value.kind === 'number' || value.kind === 'date' || value.kind === 'bool') {
      return value.num;
    }
    return -1;
  }

  private dateValue(fieldMap: FieldMap, field: string, uniqueId: number,
    records: Array<Uint8Array | null>, varData: Var2Data): number {
    const value = this.fieldReader.read(fieldMap, field, uniqueId, records, varData);
    if (value === null || value.kind !== 'date') {
      return -1;
    }
    return value.num;
  }

  private textValue(fieldMap: FieldMap, field: string, uniqueId: number,
    records: Array<Uint8Array | null>, varData: Var2Data): string {
    const value = this.fieldReader.read(fieldMap, field, uniqueId, records, varData);
    if (value === null || value.kind !== 'string') {
      return '';
    }
    return value.str;
  }

  private durationValue(fieldMap: FieldMap, field: string, uniqueId: number,
    records: Array<Uint8Array | null>, varData: Var2Data): FieldValue | null {
    const value = this.fieldReader.read(fieldMap, field, uniqueId, records, varData);
    if (value === null || value.kind !== 'duration') {
      return null;
    }
    return value;
  }

  private fieldMapData(primaryKey: number, legacyKey: number): Uint8Array {
    const primary = this.props.bytes(primaryKey);
    if (primary !== null) {
      return primary;
    }
    const legacy = this.props.bytes(legacyKey);
    if (legacy !== null) {
      return legacy;
    }
    throw new Error('项目缺少字段映射定义（仅支持 MPP14 文件）');
  }

  private required(name: string): Uint8Array {
    const data = this.cfbf.stream(Reader14.PROJECT_DIR + '/' + name);
    if (data === null) {
      throw new Error('缺少数据流: ' + name);
    }
    return data;
  }

  private isProject15(): boolean {
    const compObjData = this.cfbf.stream('\x01CompObj');
    if (compObjData === null) {
      return true;
    }
    const name = CompObjInfo.parse(compObjData).applicationName;
    const idx = name.lastIndexOf(' ');
    const version = idx >= 0 ? name.substring(idx + 1) : '';
    const major = parseInt(version.split('.')[0], 10);
    return isNaN(major) ? true : major > 14;
  }

  private static relationType(code: number): string {
    if (code === 0) {
      return 'FF';
    }
    if (code === 2) {
      return 'SF';
    }
    if (code === 3) {
      return 'SS';
    }
    return 'FS';
  }

  private static metaBit(record: Uint8Array | null, offset: number, mask: number): boolean {
    if (record === null || offset >= record.length) {
      return false;
    }
    return (record[offset] & mask) !== 0;
  }

  private static linkHierarchy(tasks: MppTask[]): void {
    const stack: MppTask[] = [];
    for (let i = 0; i < tasks.length; i++) {
      const task = tasks[i];
      const level = task.outlineLevel;
      if (level < 0) {
        continue;
      }
      while (stack.length > 0 && stack[stack.length - 1].outlineLevel >= level) {
        stack.pop();
      }
      if (stack.length > 0) {
        task.parent = stack[stack.length - 1];
        task.parent.children.push(task);
      }
      stack.push(task);
    }
  }
}

/** 对外入口：解析 .mpp 字节数组。 */
export class MppParser {
  static readonly SUPPORTED_FORMATS: string[] = [
    'MSProject.MPP14', 'MSProject.MPT14', 'MSProject.GLOBAL14'
  ];

  static parse(data: Uint8Array, fileName: string): MppProject {
    const cfbf = new CompoundFile(data);
    const compObjData = cfbf.stream('\x01CompObj');
    if (compObjData === null) {
      throw new Error('不是 MS Project 文件（缺少 CompObj 流）');
    }
    const compObj = CompObjInfo.parse(compObjData);
    if (MppParser.SUPPORTED_FORMATS.indexOf(compObj.fileFormat) < 0) {
      throw new Error('不支持的文件格式: ' + compObj.fileFormat + '（仅支持 Project 2010-2021 的 MPP14）');
    }
    const propsData = cfbf.stream(Reader14.PROJECT_DIR + '/Props');
    if (propsData === null) {
      throw new Error('缺少项目 Props 流，文件可能已损坏');
    }
    const project = new MppProject();
    project.fileName = fileName;
    project.fileFormat = compObj.fileFormat;
    project.applicationName = compObj.applicationName;

    const reader = new Reader14(cfbf, new Props(propsData));
    project.tasks = reader.readTasks();
    project.resources = reader.readResources();

    const taskUids = new Set<number>();
    for (let i = 0; i < project.tasks.length; i++) {
      taskUids.add(project.tasks[i].uniqueId);
    }
    project.assignments = reader.readAssignments(taskUids);
    reader.readRelations(project.tasks);

    MppParser.attachResources(project);
    MppParser.computeRange(project);
    MppParser.resolveTitle(project);
    return project;
  }

  /** 把分配关系映射成任务上的资源名，并统计资源被分配的任务数。 */
  private static attachResources(project: MppProject): void {
    const resourceByUid = new Map<number, MppResource>();
    for (let i = 0; i < project.resources.length; i++) {
      resourceByUid.set(project.resources[i].uniqueId, project.resources[i]);
    }
    const taskByUid = new Map<number, MppTask>();
    for (let i = 0; i < project.tasks.length; i++) {
      taskByUid.set(project.tasks[i].uniqueId, project.tasks[i]);
    }
    for (let i = 0; i < project.assignments.length; i++) {
      const assignment = project.assignments[i];
      const task = taskByUid.get(assignment.taskUniqueId);
      const resource = resourceByUid.get(assignment.resourceUniqueId);
      if (task === undefined || resource === undefined) {
        continue;
      }
      resource.assignedTaskCount += 1;
      if (resource.name !== '' && task.resourceNames.indexOf(resource.name) < 0) {
        task.resourceNames.push(resource.name);
      }
    }
  }

  private static computeRange(project: MppProject): void {
    let start = -1;
    let finish = -1;
    for (let i = 0; i < project.tasks.length; i++) {
      const task = project.tasks[i];
      if (task.startMs >= 0 && (start < 0 || task.startMs < start)) {
        start = task.startMs;
      }
      if (task.finishMs >= 0 && task.finishMs > finish) {
        finish = task.finishMs;
      }
    }
    project.startMs = start;
    project.finishMs = finish;
  }

  private static resolveTitle(project: MppProject): void {
    for (let i = 0; i < project.tasks.length; i++) {
      if (project.tasks[i].outlineLevel === 0 && project.tasks[i].name !== '') {
        project.title = project.tasks[i].name;
        return;
      }
    }
    project.title = project.tasks.length > 0 ? project.tasks[0].name : project.fileName;
  }
}
