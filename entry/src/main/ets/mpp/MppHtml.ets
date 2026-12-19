import { Decode } from './Decode';
import { MppAssignment, MppProject, MppResource, MppTask } from './Model';

/**
 * 把解析结果渲染成 HTML（任务表 + 甘特图 + 资源/分配/备注）。
 * 由 ArkWeb 加载，避免使用原生表格组件带来的性能问题。
 */
export class MppHtml {
  static welcome(): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>body{font-family:sans-serif;margin:0;padding:28px 22px;background:#f5f7fb;color:#233}' +
      'h1{font-size:22px;margin:0 0 6px;color:#1f3b63}p{color:#667;line-height:1.7;font-size:16px}' +
      '.tip{margin-top:18px;padding:14px 16px;background:#fff;border-radius:10px;' +
      'box-shadow:0 2px 10px rgba(30,60,100,.08);font-size:15px;color:#556}</style></head><body>' +
      '<h1>MppApp</h1><p>纯 ArkTS 实现的 Microsoft Project (.mpp) 阅读器。</p>' +
      '<p>点击上方“打开文件”选择 .mpp，或点击“样例MPP”查看内置示例。</p>' +
      '<div class="tip">支持格式：MPP14（Project 2010 – 2021）。<br>' +
      '读取内容：任务层级、开始/完成时间、工期、完成率、里程碑、前置任务、' +
      '资源、资源分配、任务备注（RTF 转纯文本）。</div></body></html>';
  }

  static error(message: string): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1"></head>' +
      '<body style="font-family:sans-serif;padding:24px;color:#b3261e;font-size:16px">' +
      '<h2 style="color:#b3261e">解析失败</h2><p style="line-height:1.6">' +
      MppHtml.esc(message) + '</p></body></html>';
  }

  static render(project: MppProject): string {
    const rangeText = project.startMs >= 0 && project.finishMs >= 0
      ? Decode.formatDate(project.startMs) + ' ~ ' + Decode.formatDate(project.finishMs)
      : '—';
    const spanDays = project.startMs >= 0 && project.finishMs >= 0
      ? Math.round((project.finishMs - project.startMs) / 86400000) : 0;

    let html = MppHtml.head(project.title, project.fileName);
    html += '<div class="page">';
    html += '<div class="hero">';
    html += '<div class="kicker">MICROSOFT PROJECT</div>';
    html += '<div class="title">' + MppHtml.esc(project.title) + '</div>';
    html += '<div class="sub">' + MppHtml.esc(project.fileName) + ' · ' +
      MppHtml.esc(project.fileFormat) + ' · ' + MppHtml.esc(project.applicationName) + '</div>';
    html += '<div class="chips">';
    html += '<span class="chip">任务 <b>' + project.tasks.length + '</b></span>';
    html += '<span class="chip">资源 <b>' + project.visibleResources().length + '</b></span>';
    html += '<span class="chip">分配 <b>' + project.assignments.length + '</b></span>';
    html += '<span class="chip">里程碑 <b>' + project.milestoneCount() + '</b></span>';
    html += '<span class="chip">工期跨度 <b>' + spanDays + '</b> 天</span>';
    html += '</div>';
    html += '<div class="range">' + rangeText + '</div>';
    html += '</div>';

    html += '<div class="card">';
    html += '<div class="card-head"><span>任务列表</span><em>' + project.tasks.length + ' 项</em></div>';
    html += '<div class="table-wrap"><table class="tasks">';
    html += '<thead><tr><th class="c-id">ID</th><th class="c-name">任务名称</th>' +
      '<th class="c-res">资源</th><th class="c-dur">工期</th><th class="c-date">开始</th>' +
      '<th class="c-date">完成</th><th class="c-pct">完成率</th><th class="c-pred">前置任务</th>' +
      '<th class="c-gantt">甘特图</th></tr></thead><tbody>';
    for (let i = 0; i < project.tasks.length; i++) {
      html += MppHtml.taskRow(project, project.tasks[i]);
    }
    html += '</tbody></table></div></div>';

    html += MppHtml.resourceCard(project);
    html += MppHtml.notesCard(project);
    html += MppHtml.assignmentCard(project);
    html += '<div class="foot">由 MppApp 使用纯 ArkTS 解析 · 无第三方库 · ' +
      '支持 MPP14（Project 2010–2021）</div>';
    html += '</div></body></html>';
    return html;
  }

  private static head(title: string, fileName: string): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<title>' + MppHtml.esc(title) + ' · ' + MppHtml.esc(fileName) + '</title>' +
      '<style>' +
      '*{box-sizing:border-box}' +
      'body{margin:0;background:#eef2f8;color:#243244;' +
      'font-family:"HarmonyOS Sans","PingFang SC","Microsoft YaHei",sans-serif;font-size:13px}' +
      '.page{max-width:1280px;margin:0 auto;padding:18px 14px 30px}' +
      '.hero{background:linear-gradient(135deg,#1f3b63,#2f6bb0);color:#fff;border-radius:14px;' +
      'padding:20px 20px 16px;box-shadow:0 8px 22px rgba(31,59,99,.25)}' +
      '.kicker{font-size:10px;letter-spacing:2px;opacity:.7;margin-bottom:6px}' +
      '.title{font-size:23px;font-weight:700;line-height:1.3}' +
      '.sub{font-size:12px;opacity:.82;margin-top:6px;word-break:break-all}' +
      '.chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px}' +
      '.chip{background:rgba(255,255,255,.16);border:1px solid rgba(255,255,255,.22);' +
      'border-radius:999px;padding:4px 11px;font-size:12px}' +
      '.chip b{font-size:13px}' +
      '.range{margin-top:12px;font-size:12px;opacity:.85}' +
      '.card{background:#fff;border-radius:12px;margin-top:14px;' +
      'box-shadow:0 3px 14px rgba(31,59,99,.08);overflow:hidden}' +
      '.card-head{display:flex;justify-content:space-between;align-items:center;' +
      'padding:13px 16px;border-bottom:1px solid #edf1f7;font-weight:700;font-size:14px;color:#1f3b63}' +
      '.card-head em{font-style:normal;font-weight:400;color:#8b97a8;font-size:12px}' +
      '.table-wrap{overflow:auto;-webkit-overflow-scrolling:touch}' +
      'table{border-collapse:collapse;width:100%;min-width:1040px}' +
      'th{position:sticky;top:0;background:#f7f9fd;color:#5b6b80;font-weight:600;' +
      'font-size:12px;text-align:left;padding:9px 8px;border-bottom:1px solid #e6ecf5;white-space:nowrap}' +
      'td{padding:7px 8px;border-bottom:1px solid #f0f3f8;vertical-align:middle}' +
      'tr:hover td{background:#f8fbff}' +
      '.c-id{width:44px;text-align:right}.c-name{min-width:250px}.c-res{min-width:100px;color:#5b6b80}' +
      '.c-dur{width:78px;white-space:nowrap;color:#5b6b80}.c-date{width:86px;white-space:nowrap;color:#5b6b80}' +
      '.c-pct{width:92px}.c-pred{width:104px;color:#8a6d3b;font-size:12px}' +
      '.c-gantt{width:290px;min-width:250px}' +
      '.nm{display:flex;align-items:center;gap:5px;line-height:1.45}' +
      'tr.sum td{background:#f6f9ff}' +
      'tr.sum .nm{font-weight:700;color:#1f3b63}' +
      '.diamond{display:inline-block;width:9px;height:9px;background:#e08a2b;' +
      'transform:rotate(45deg);flex:0 0 auto}' +
      '.pct{display:flex;align-items:center;gap:6px}' +
      '.pctbar{flex:1;height:6px;background:#e9eef6;border-radius:3px;overflow:hidden;min-width:34px}' +
      '.pctbar i{display:block;height:100%;background:#4a90d9}' +
      '.pct span{font-size:11px;color:#728094;width:34px;text-align:right}' +
      '.track{position:relative;height:16px;background:#f4f7fc;border-radius:3px;overflow:hidden}' +
      '.track:after{content:"";position:absolute;left:0;right:0;top:50%;height:1px;background:#e4eaf3}' +
      '.bar{position:absolute;top:5px;height:6px;background:#4a90d9;border-radius:3px;z-index:1}' +
      '.bar.s{background:#2f5597;height:8px;top:4px}' +
      '.msd{position:absolute;width:10px;height:10px;top:3px;margin-left:-5px;' +
      'background:#e08a2b;transform:rotate(45deg);z-index:2}' +
      '.res-list{display:flex;flex-wrap:wrap;gap:6px;padding:12px 16px}' +
      '.res{background:#f2f6fd;border:1px solid #e2eaf7;border-radius:8px;padding:7px 10px;' +
      'font-size:12px;color:#31445f}' +
      '.res b{color:#1f3b63}' +
      '.res small{color:#8b97a8;margin-left:6px}' +
      'details.card>summary{cursor:pointer;padding:13px 16px;font-weight:700;color:#1f3b63;' +
      'font-size:14px;list-style:none}' +
      'details.card>summary:after{content:"▾";float:right;color:#9aa8ba}' +
      'details.card[open]>summary{border-bottom:1px solid #edf1f7}' +
      '.note{padding:10px 16px;border-bottom:1px solid #f0f3f8}' +
      '.note h4{margin:0 0 5px;font-size:13px;color:#1f3b63}' +
      '.note p{margin:0;color:#4d5c70;line-height:1.65;white-space:pre-wrap;font-size:12.5px}' +
      '.empty{padding:16px;color:#93a0b2;font-size:12.5px}' +
      '.assign-table{min-width:760px}' +
      '.foot{text-align:center;color:#93a0b2;font-size:11.5px;margin-top:20px;line-height:1.7}' +
      '@media (max-width:620px){.title{font-size:19px}.page{padding:10px 8px 24px}}' +
      '</style></head><body>';
  }

  private static taskRow(project: MppProject, task: MppTask): string {
    const summary = task.isSummary();
    let rowClass = '';
    if (summary) {
      rowClass = ' class="sum"';
    }
    const indent = task.outlineLevel > 0 ? task.outlineLevel * 15 : 0;
    let name = '<div class="nm" style="padding-left:' + indent + 'px">';
    if (task.milestone) {
      name += '<span class="diamond"></span>';
    }
    name += '<span>' + MppHtml.esc(task.name) + '</span></div>';

    const pct = Math.max(0, Math.min(100, Math.round(task.percentComplete)));
    const pctCell = '<div class="pct"><div class="pctbar"><i style="width:' + pct + '%"></i></div>' +
      '<span>' + pct + '%</span></div>';

    return '<tr' + rowClass + '>' +
      '<td class="c-id">' + task.id + '</td>' +
      '<td class="c-name">' + name + '</td>' +
      '<td class="c-res">' + MppHtml.esc(task.resourcesText()) + '</td>' +
      '<td class="c-dur">' + Decode.formatDuration(task.durationValue, task.durationUnits) + '</td>' +
      '<td class="c-date">' + Decode.formatDate(task.startMs) + '</td>' +
      '<td class="c-date">' + Decode.formatDate(task.finishMs) + '</td>' +
      '<td class="c-pct">' + pctCell + '</td>' +
      '<td class="c-pred">' + MppHtml.esc(task.predecessorsText()) + '</td>' +
      '<td class="c-gantt">' + MppHtml.gantt(project, task, summary) + '</td>' +
      '</tr>';
  }

  private static gantt(project: MppProject, task: MppTask, summary: boolean): string {
    if (project.startMs < 0 || project.finishMs <= project.startMs || task.startMs < 0) {
      return '<div class="track"></div>';
    }
    const span = project.finishMs - project.startMs;
    let left = (task.startMs - project.startMs) / span * 100;
    if (left < 0) {
      left = 0;
    }
    if (left > 100) {
      left = 100;
    }
    if (task.milestone) {
      return '<div class="track"><div class="msd" style="left:' + left.toFixed(2) + '%"></div></div>';
    }
    const finish = task.finishMs >= task.startMs ? task.finishMs : task.startMs;
    let width = (finish - task.startMs) / span * 100;
    if (width < 0.8) {
      width = 0.8;
    }
    if (left + width > 100) {
      width = 100 - left;
    }
    return '<div class="track"><div class="bar' + (summary ? ' s' : '') + '" style="left:' +
      left.toFixed(2) + '%;width:' + width.toFixed(2) + '%"></div></div>';
  }

  private static resourceCard(project: MppProject): string {
    const resources = project.visibleResources();
    let html = '<div class="card"><div class="card-head"><span>资源</span><em>' +
      resources.length + ' 个</em></div>';
    if (resources.length === 0) {
      html += '<div class="empty">没有读取到资源。</div>';
    } else {
      html += '<div class="res-list">';
      for (let i = 0; i < resources.length; i++) {
        const r = resources[i];
        html += '<div class="res"><b>' + MppHtml.esc(r.name) + '</b>' +
          '<small>#' + r.id + ' · ' + r.assignedTaskCount + ' 项任务</small></div>';
      }
      html += '</div>';
    }
    return html + '</div>';
  }

  private static notesCard(project: MppProject): string {
    let count = 0;
    for (let i = 0; i < project.tasks.length; i++) {
      if (project.tasks[i].notes !== '') {
        count += 1;
      }
    }
    if (count === 0) {
      return '';
    }
    let html = '<details class="card"><summary>任务备注（' + count + '）</summary>';
    for (let i = 0; i < project.tasks.length; i++) {
      const task = project.tasks[i];
      if (task.notes === '') {
        continue;
      }
      html += '<div class="note"><h4>' + task.id + ' · ' + MppHtml.esc(task.name) + '</h4>' +
        '<p>' + MppHtml.esc(task.notes) + '</p></div>';
    }
    return html + '</details>';
  }

  private static assignmentCard(project: MppProject): string {
    if (project.assignments.length === 0) {
      return '';
    }
    const resourceByUid = new Map<number, MppResource>();
    for (let i = 0; i < project.resources.length; i++) {
      resourceByUid.set(project.resources[i].uniqueId, project.resources[i]);
    }
    const taskByUid = new Map<number, MppTask>();
    for (let i = 0; i < project.tasks.length; i++) {
      taskByUid.set(project.tasks[i].uniqueId, project.tasks[i]);
    }

    let html = '<details class="card"><summary>资源分配（' + project.assignments.length + '）</summary>' +
      '<div class="table-wrap"><table class="assign-table"><thead><tr>' +
      '<th>任务</th><th>资源</th><th>投入</th><th>工时</th><th>开始</th><th>完成</th>' +
      '</tr></thead><tbody>';
    for (let i = 0; i < project.assignments.length; i++) {
      const a = project.assignments[i];
      const task = taskByUid.get(a.taskUniqueId);
      const resource = resourceByUid.get(a.resourceUniqueId);
      const taskName = task === undefined ? '#' + a.taskUniqueId : task.name;
      const resourceName = resource === undefined ? '' : resource.name;
      html += '<tr><td>' + MppHtml.esc(taskName) + '</td><td>' + MppHtml.esc(resourceName) + '</td>' +
        '<td>' + Decode.round2(a.units) + '%</td>' +
        '<td>' + Decode.formatDuration(a.workValue, a.workUnits) + '</td>' +
        '<td>' + Decode.formatDate(a.startMs) + '</td>' +
        '<td>' + Decode.formatDate(a.finishMs) + '</td></tr>';
    }
    return html + '</tbody></table></div></details>';
  }

  private static esc(text: string): string {
    let out = '';
    for (let i = 0; i < text.length; i++) {
      const ch = text.charAt(i);
      if (ch === '&') {
        out += '&amp;';
      } else if (ch === '<') {
        out += '&lt;';
      } else if (ch === '>') {
        out += '&gt;';
      } else if (ch === '"') {
        out += '&quot;';
      } else if (ch === '\'') {
        out += '&#39;';
      } else {
        out += ch;
      }
    }
    return out;
  }
}
