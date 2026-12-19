import { Decode } from './Decode';

/** 资源。 */
export class MppResource {
  uniqueId: number = 0;
  id: number = 0;
  name: string = '';
  notes: string = '';
  assignedTaskCount: number = 0;
}

/** 任务依赖（前置任务关系）。 */
export class MppRelation {
  predecessorTaskId: number = 0;
  /** FS / SS / FF / SF */
  type: string = 'FS';
  lagValue: number = 0;
  lagUnits: string = 'days';

  lagText(): string {
    if (this.lagValue === 0) {
      return '';
    }
    const sign = this.lagValue > 0 ? '+' : '-';
    return sign + Decode.round2(Math.abs(this.lagValue)) + this.unitLabel();
  }

  private unitLabel(): string {
    if (this.lagUnits === 'hours' || this.lagUnits === 'elapsed_hours') {
      return 'h';
    }
    if (this.lagUnits === 'weeks' || this.lagUnits === 'elapsed_weeks') {
      return 'w';
    }
    return 'd';
  }
}

/** 资源分配。 */
export class MppAssignment {
  uniqueId: number = 0;
  taskUniqueId: number = 0;
  resourceUniqueId: number = -1;
  units: number = 0;
  workValue: number = 0;
  workUnits: string = 'hours';
  startMs: number = -1;
  finishMs: number = -1;
  notes: string = '';
}

/** 任务。 */
export class MppTask {
  uniqueId: number = 0;
  id: number = 0;
  name: string = '';
  startMs: number = -1;
  finishMs: number = -1;
  durationValue: number = 0;
  durationUnits: string = '';
  outlineLevel: number = -1;
  percentComplete: number = 0;
  milestone: boolean = false;
  active: boolean = true;
  manual: boolean = false;
  notes: string = '';
  constraintName: string = '';
  constraintDateMs: number = -1;
  resourceNames: string[] = [];
  predecessors: MppRelation[] = [];
  children: MppTask[] = [];
  parent: MppTask | null = null;

  isSummary(): boolean {
    return this.children.length > 0;
  }

  durationText(): string {
    return Decode.formatDuration(this.durationValue, this.durationUnits);
  }

  predecessorsText(): string {
    const parts: string[] = [];
    for (let i = 0; i < this.predecessors.length; i++) {
      const r = this.predecessors[i];
      parts.push(r.predecessorTaskId + r.type + r.lagText());
    }
    return parts.join(', ');
  }

  resourcesText(): string {
    return this.resourceNames.join('、');
  }
}

/** 解析结果。 */
export class MppProject {
  fileName: string = '';
  fileFormat: string = '';
  applicationName: string = '';
  title: string = '';
  tasks: MppTask[] = [];
  resources: MppResource[] = [];
  assignments: MppAssignment[] = [];
  startMs: number = -1;
  finishMs: number = -1;

  summaryTaskCount(): number {
    let count = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].isSummary()) {
        count += 1;
      }
    }
    return count;
  }

  milestoneCount(): number {
    let count = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].milestone) {
        count += 1;
      }
    }
    return count;
  }

  noteTaskCount(): number {
    let count = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].notes !== '') {
        count += 1;
      }
    }
    return count;
  }

  /** 有效资源（过滤 MS Project 内部占位资源，uniqueId 为负）。 */
  visibleResources(): MppResource[] {
    const list: MppResource[] = [];
    for (let i = 0; i < this.resources.length; i++) {
      if (this.resources[i].uniqueId >= 0 && this.resources[i].name !== '') {
        list.push(this.resources[i]);
      }
    }
    return list;
  }
}
