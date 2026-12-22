// 本机存储。App 自己的文件夹里只放同步进度；整理好的内容都在用户的资料文件夹（library.dart）。
//   <dir>/state.json            设置 + 每条录音的状态
//   <dir>/raw/<stem>.opus.part  正在从卡上拉的（断了接着拉）
//   <dir>/raw/<stem>.opus       拉完、还没传上云的（转写好就删）
//   <资料>/.xiaoer/<stem>.json   逐字稿 + 场景（App 的索引）  <资料>/录音/<stem>.m4a  播放用
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'analyze.dart';
import 'drafts.dart';
import 'library.dart';
import 'note_doc.dart';
import 'note_store.dart';
import 'templates.dart';
import 'todos.dart';

class Scene {
  final Map<String, dynamic> d;
  final String stem; // 属于哪条录音（播放、取全文用）
  Scene(this.d, this.stem);
  String get id => d['id'] ?? '';
  // 按录音当时的墙上时间显示（不换算成本机 / UTC）：只取 ISO 串的前 19 位
  DateTime get start => DateTime.parse(d['start'].toString().substring(0, 19));
  DateTime get end => DateTime.parse(d['end'].toString().substring(0, 19));
  String get category => catKey(d['category'] ?? '');
  String get title => d['title'] ?? '';
  String get event => d['event'] ?? '';
  String get place => d['place'] ?? '';
  double get offset => (d['offset'] as num?)?.toDouble() ?? 0;
  List<String> strs(String k) => List<String>.from(d[k] ?? const []);
  List<Map<String, dynamic>> pairs(String k) => List<Map<String, dynamic>>.from(d[k] ?? const []);
  List<String> get people => strs('people');
  List<String> get views => strs('views');
  List<String> get valuable => strs('valuable');
  List<Map<String, dynamic>> get memorable => pairs('memorable');
  // 我在待确认里点了「不是任务」的（dismissed）：每日 md、笔记、件数、按人看、交给 AI 的都不再当待办。
  // 要看全部（待确认、纠正、合并）的直接用 pairs()。
  List<Map<String, dynamic>> get actions => [for (final a in pairs('actions')) if (a['dismissed'] != true) a];
  List<Map<String, dynamic>> get reminders => [for (final a in pairs('reminders')) if (a['dismissed'] != true) a];
  /// 按「待办 / 提醒」分好的（我改过类型的听我的），给人看的清单用；上面两个是模型原来的分法，下标跟台账、命令对得上。
  List<Map<String, dynamic>> get steps => _typed(false);
  List<Map<String, dynamic>> get reminds => _typed(true);
  List<Map<String, dynamic>> _typed(bool reminder) => [
        for (final (k, l) in reminder ? [('reminders', reminders), ('actions', actions)] : [('actions', actions), ('reminders', reminders)])
          for (final a in l) if (isReminder(k, a) == reminder) a,
      ];
  List<List<String>> get text => [for (final x in (d['text'] as List? ?? const [])) List<String>.from(x)];
  // 开会 / 商业洽谈才有：云端单独整理的标准会议纪要（结构化 + 可直接复制的 Markdown）
  Map<String, dynamic>? get minutes => d['minutes'] == null ? null : Map<String, dynamic>.from(d['minutes']);
  String get minutesMd => d['minutes_md'] ?? '';
  String get subject => d['subject'] ?? ''; // 现场调研的对象
  String get body => d['body'] ?? ''; // 按类别模板整理好的笔记（Markdown）；旧版数据没有
  bool get noise => category == noiseCat;
  int get todo => [...actions, ...reminders].where((t) => t['done'] != true).length; // 还没打勾的
  String get dayKey => d['start'].toString().substring(0, 10);
}

/// 这条录音从哪来的（看名字前缀）：录音豆 / iPhone（语音备忘录）/ 现场会议 / 小耳语音 / 录音卡。
String sourceOf(String stem) => stem.startsWith('bean')
    ? '录音豆'
    : stem.startsWith('iphone')
    ? 'iPhone'
    : stem.startsWith('live')
        ? '现场会议'
        : stem.startsWith('memo')
            ? '随手记'
            : stem.startsWith('voice') || stem.startsWith('note')
            ? '小耳语音'
            : '录音卡';

class Rec {
  String stem;
  int size;
  String stage; // card 在卡上 · pulling 拉取中 · pulled 已拉 · uploading · processing 云端转写 · review 待你决定（录音豆的：看过文字再决定搬不搬）· transcribed 待整理 · analyzing 整理中 · done · error
  int got = 0; // 已拉字节
  int progress = 0; // 云端进度 0–100
  String? job;
  String? stream; // 边拉边传：云端那条的 id（拉完 finish 后挪到 job）
  int sent = 0; // 边拉边传：已经传上去几段
  bool noStream = false; // 云端那条坏了：这条改回拉完一次性上传
  double bps = 0; // 这一轮从卡上拉的实测速度（字节/秒），不存
  String? error;
  bool deletedOnCard = false;
  int tried = 0; // 上次整理失败的时间（ms），隔一会儿再试
  Rec(this.stem, this.size, this.stage);

  Map<String, dynamic> toJson() => {
        'stem': stem, 'size': size, 'stage': stage, 'got': got, 'progress': progress,
        'job': job, 'error': error, 'deletedOnCard': deletedOnCard, 'tried': tried,
        if (stream != null) 'stream': stream,
        if (sent > 0) 'sent': sent,
        if (noStream) 'noStream': true,
      };
  static Rec fromJson(Map<String, dynamic> j) => Rec(j['stem'], j['size'] ?? 0, j['stage'] ?? 'card')
    ..got = j['got'] ?? 0
    ..progress = j['progress'] ?? 0
    ..job = j['job']
    ..stream = j['stream']
    ..sent = j['sent'] ?? 0
    ..noStream = j['noStream'] ?? false
    ..error = j['error']
    ..deletedOnCard = j['deletedOnCard'] ?? false
    ..tried = j['tried'] ?? 0;
}

class Store extends ChangeNotifier {
  final Directory dir;
  Map<String, dynamic> settings = {};
  final Map<String, Rec> recs = {};
  final Map<String, List<Scene>> _scenes = {}; // stem → 场景
  Library? _lib;
  Library get lib => _lib!;
  set lib(Library l) => _lib = l;
  bool get hasLib => _lib != null;
  List<Draft>? _drafts;

  Store(this.dir);

  File get _state => File('${dir.path}/state.json');
  File raw(String stem, {bool part = false}) => File('${dir.path}/raw/$stem.opus${part ? '.part' : ''}');
  File result(String stem) => lib.data(stem);
  File audio(String stem) => lib.audio(stem);

  Future<void> load() async {
    await Directory('${dir.path}/raw').create(recursive: true);
    if (await _state.exists()) {
      final j = jsonDecode(await _state.readAsString());
      settings = Map<String, dynamic>.from(j['settings'] ?? {});
      for (final r in (j['recs'] as List? ?? [])) {
        final rec = Rec.fromJson(Map<String, dynamic>.from(r));
        recs[rec.stem] = rec;
      }
    }
    lib = Library(Directory((settings['library'] as String?) ?? (await Library.defaultDir()).path));
    await lib.ensure();
    await migrateOld(dir, lib);
    await reload();
  }

  /// 资料文件夹里的索引全读一遍（换了文件夹 / 外面删了文件后也用它）。
  Future<void> reload() async {
    _scenes.clear();
    _drafts = null;
    var miss = 0;
    final d = Directory('${lib.path}/.xiaoer');
    if (await d.exists()) {
      for (final f in d.listSync().whereType<File>().where((f) => f.path.endsWith('.json'))) {
        try {
          await _loadScenes(f.uri.pathSegments.last.replaceAll(RegExp(r'\.json$'), ''));
        } catch (_) {
          miss++; // 多半是被 iCloud 挪到云上了（Mac 上读这种文件直接报错、不干等），下回来再读
        }
      }
    }
    unreadable = miss;
    notifyListeners();
  }

  /// 上次 [reload] 有几条没读出来（文稿开了 iCloud「优化存储」、文件被挪到云上）。大于 0 时隔一会儿再读。
  int unreadable = 0;

  Future<void> moveLibrary(String path) async {
    settings['library'] = path;
    lib = Library(Directory(path));
    await lib.ensure();
    await save();
    await reload();
  }

  Future<void> _saving = Future.value();

  /// 排队写：同步时会连着存好几次，并发写同一个临时文件会互相踩。
  /// [notify] false：只是进度（拉卡、上传到第几段），存盘但不叫界面整页重画。
  Future<void> save({bool notify = true}) => _saving = _saving.catchError((_) {}).then((_) async {
        final tmp = File('${_state.path}.tmp');
        await tmp.writeAsString(jsonEncode({'settings': settings, 'recs': recs.values.map((r) => r.toJson()).toList()}));
        await tmp.rename(_state.path);
        if (notify) notifyListeners();
      });

  Future<void> _loadScenes(String stem) async {
    final f = result(stem);
    if (!await f.exists()) return;
    final j = jsonDecode(await f.readAsString());
    _scenes[stem] = [for (final s in (j['scenes'] as List? ?? [])) Scene(Map<String, dynamic>.from(s), stem)];
  }

  Map<String, dynamic>? readResult(String stem) {
    final f = result(stem);
    return f.existsSync() ? Map<String, dynamic>.from(jsonDecode(f.readAsStringSync())) : null;
  }

  /// 界面上用：读不出来（文件被 iCloud 挪到云上、读到一半坏了）就当没有，不抛错（画页面时抛错整页就灰了）。
  /// 流程里别用它：「没有索引」在流程里意思是做完了，读不出 ≠ 没有。
  Map<String, dynamic>? peekResult(String stem) {
    try {
      return readResult(stem);
    } catch (_) {
      return null;
    }
  }

  /// 存一条录音的结果：索引 + 每段的笔记文件 + 那几天的时间线。
  /// 重新切分 / 合并后不在了的段：笔记文件删掉，调研对象文件和观点库里它那块拿掉。
  Future<void> putResult(String stem, Map<String, dynamic> res) async {
    final before = [for (final s in _scenes[stem] ?? const <Scene>[]) (s.id, s.d['file'] as String?, s.category, s.subject, s.dayKey)];
    final scenes = [for (final s in (res['scenes'] as List? ?? const [])) Scene(Map<String, dynamic>.from(s), stem)];
    for (final s in scenes.where((s) => !s.noise && !s.stem.startsWith('memo'))) {
      await lib.writeNote(s); // 随手记的 md 在 随手记/（note_store.writeNotesFile），不在类别文件夹里另存一份
    }
    final files = {for (final s in scenes) s.d['file']};
    for (final (id, file, cat, subject, _) in before) {
      if (file != null && !files.contains(file) && file.startsWith('${lib.path}/') && await File(file).exists()) {
        await File(file).delete();
      }
      final now = scenes.where((s) => s.id == id).firstOrNull;
      if (cat == '现场调研' && subject.isNotEmpty && (now?.category != cat || now?.subject != subject)) {
        await lib.forget(id, subject: subject);
      }
      if (cat == '个人感悟' && now?.category != cat) await lib.forget(id, ideas: true);
    }
    res['scenes'] = [for (final s in scenes) s.d];
    await result(stem).writeAsString(prettyJson(res));
    _scenes[stem] = scenes;
    for (final day in {for (final s in scenes) s.dayKey, for (final b in before) b.$5}) {
      await lib.writeDay(day, days[day] ?? []);
    }
    notifyListeners();
  }

  /// 随手记（11-13）：新建一条，没有录音，一段「自言自语」，标题跟着第一行走。返回那一段。
  Future<Scene> newMemo([DateTime? at]) async {
    final t = at ?? DateTime.now();
    String p(int n) => n.toString().padLeft(2, '0');
    final iso = '${t.year}-${p(t.month)}-${p(t.day)}T${p(t.hour)}:${p(t.minute)}:${p(t.second)}';
    final stem = 'memo${t.year}${p(t.month)}${p(t.day)}-${p(t.hour)}${p(t.minute)}${p(t.second)}';
    await putResult(stem, {
      'start': iso,
      'lines': [],
      'title': '',
      'notes': '',
      'notes_meta': [],
      'source': '随手记',
      'scenes': [
        {
          'id': '${stem.substring(4)}-memo', 'recording': stem, 'offset': 0.0, 'start': iso, 'end': iso,
          'category': '自言自语', 'title': '随手记', 'event': '', 'place': '', 'people': [], 'subject': '',
          'reminders': [], 'actions': [], 'text': [], 'body': '',
        },
      ],
    });
    return _scenes[stem]!.first;
  }

  /// 删掉一条（随手记用）：索引、段的笔记文件、那天的时间线都拿掉。
  Future<void> dropRecording(String stem) async {
    final res = readResult(stem);
    if (res == null) return;
    await putResult(stem, {...res, 'scenes': []});
    final f = result(stem);
    if (await f.exists()) await f.delete();
    final start = DateTime.tryParse('${res['start'] ?? ''}'.padRight(19).substring(0, 19).trim());
    if (stem.startsWith('memo') && start != null) await lib.deleteMemoFile(stem, start);
    _scenes.remove(stem);
    recs.remove(stem);
    notifyListeners();
  }

  /// 改了一段（重新整理过）：写回索引和笔记。
  Future<void> putScene(Scene s) async {
    final res = readResult(s.stem);
    if (res == null) return;
    res['scenes'] = [for (final x in _scenes[s.stem] ?? <Scene>[]) x.id == s.id ? s.d : x.d];
    await putResult(s.stem, res);
  }

  /// 给一条待办打勾 / 取消：记在那一条里（done: true），写回索引，每日/ 里的 [ ] 跟着变。
  Future<void> setTodoDone(Todo t, bool done) async {
    // 笔记里来的：勾笔记那一行（笔记是唯一真相），再从笔记重算
    if (await editNoteTodo(t, (x, m, id) => setLineDone(x, m, id, done))) return;
    final l = t.scene.d[t.kind];
    if (l is! List || t.index >= l.length) return;
    final m = Map<String, dynamic>.from(l[t.index]);
    if (done) {
      m['done'] = true;
    } else {
      m.remove('done');
    }
    // 换成新列表而不是改原列表那一格：原列表可能带着更窄的类型（比如 List<Map<String, String>>），塞不进 bool
    t.scene.d[t.kind] = [for (final (i, x) in l.indexed) i == t.index ? m : x];
    await putScene(t.scene);
  }

  /// 给一件事写备注（空的 = 删掉）/ 标成提醒或待办。不算确认，还留在待确认里；重新整理时记得。
  Future<void> annotateTodo(Todo old, {String? note, bool? reminder}) async {
    // 弹窗开着的时候这条录音可能刚重新整理过：按原文重新找到它，别写到别的事上
    final s = (_scenes[old.scene.stem] ?? const <Scene>[]).where((x) => x.id == old.scene.id).firstOrNull;
    final same = [if (s != null) for (final x in todosOf([s])) if (x.text == old.text) x];
    final t = same.where((x) => x.kind == old.kind && x.index == old.index).firstOrNull ?? same.firstOrNull;
    if (t == null) throw StateError('这段刚重新整理过，找不到这件事了');
    final type = reminder == null ? null : (reminder ? 'reminder' : 'todo');
    // 笔记里来的：记在笔记那一行的身份上，从笔记重算也带着
    if (await editNoteTodo(t, (x, _, _) => x, meta: (m) {
      if (note != null) m.note = note;
      if (type != null) m.type = type;
    })) {
      return;
    }
    final l = t.scene.d[t.kind] as List;
    final m = Map<String, dynamic>.from(l[t.index]);
    if (note != null) note.isEmpty ? m.remove('note') : m['note'] = note;
    if (type != null) m['type'] = type;
    t.scene.d[t.kind] = [for (final (i, x) in l.indexed) i == t.index ? m : x];
    await putScene(t.scene);
    for (final fix in [
      if (note != null) {'kind': 'note', 'note': note},
      if (type != null) {'kind': 'type', 'type': type},
    ]) {
      await lib.addFix({
        'at': _isoTz(DateTime.now()),
        'by': '我',
        'src': '录音卡 App · 待办',
        'rec': t.scene.stem,
        'scene': t.scene.id,
        'list': t.kind,
        't': '${m['t'] ?? ''}',
        'text': '${m['text'] ?? ''}',
        'said': '${m['said'] ?? ''}',
        'fix': fix,
      });
    }
  }

  /// 把纠正记录套到已经整理好的录音上（不用重新整理）：比如在原型 / 别的地方纠正过的，打开待确认时就生效。
  /// 只改有变化的录音；返回改了几条录音。
  Future<int> applyStoredFixes() async {
    var n = 0;
    final stems = {for (final s in scenes) s.stem};
    for (final stem in stems) {
      final fixes = lib.fixesFor(stem);
      if (fixes.isEmpty) continue;
      final res = readResult(stem);
      if (res == null) continue;
      var changed = false;
      final raw = (res['scenes'] as List? ?? const []);
      final ids = {for (final s in raw) '${(s as Map)['id']}'};
      final scs = [
        for (final s in raw)
          () {
            final m = Map<String, dynamic>.from(s as Map);
            for (final k in const ['actions', 'reminders']) {
              final before = jsonEncode(m[k] ?? const []);
              m[k] = applyFixes(List<Map<String, dynamic>>.from(m[k] ?? const []), fixes, sceneId: '${m['id']}', sceneIds: ids, list: k);
              if (jsonEncode(m[k]) != before) changed = true;
            }
            return m;
          }(),
      ];
      if (!changed) continue;
      res['scenes'] = scs;
      await putResult(stem, res);
      n++;
    }
    // 以前写的每日 md 里，撇掉的还写成「- [ ]」：有撇掉的那几天重写一遍
    for (final day in {for (final s in scenes) if (s.pairs('actions').any((a) => a['dismissed'] == true) || s.pairs('reminders').any((a) => a['dismissed'] == true)) s.dayKey}) {
      await lib.writeDay(day, days[day] ?? []);
    }
    return n;
  }

  /// 待确认：我对拆出来的一件事做了选择。改这一条、写回索引，再记进纠正记录（重新整理时记住，也当例子）。
  /// [kind]：mine 是我的 · owner 是 [who] 的（别人答应的事，照样留着）· not_task 不是任务（撇掉，不进待办）· project 换到 [project]。
  /// 返回改之前猜的归属（写回台账时说明用）。
  Future<String> correctTodo(Todo t, String kind, {String who = '', String project = ''}) async {
    final l = t.scene.d[t.kind];
    if (l is! List || t.index >= l.length) return '';
    final m = Map<String, dynamic>.from(l[t.index]);
    final guess = '${m['who'] ?? ''}';
    // 笔记里来的（换项目除外）：改笔记那一行——是谁的写成「名字：」，不是任务变成「· 」要点；改过就算我亲手定的
    if (m['from'] == 'note' && kind != 'project') {
      final al = noteAliases();
      final ok = await editNoteTodo(
        t,
        (x, ms, id) => kind == 'not_task' ? demoteLine(x, ms, id) : setLineOwner(x, ms, id, kind == 'mine' ? '我' : who, al),
        meta: (lm) {
          lm.src = 'me';
          if (kind != 'not_task') lm.who = kind == 'mine' ? '我' : who; // 名单外的人也认（芯 +46 P2）
        },
      );
      if (ok) return guess;
    }
    // 笔记里来的换项目：记在那一行的身份上，重新整理也带着（芯 +46 P3）
    if (m['from'] == 'note' && kind == 'project') {
      if (await editNoteTodo(t, (x, _, _) => x, meta: (lm) => lm.project = project)) return guess;
    }
    switch (kind) {
      case 'mine':
        m['who'] = '我';
        m.remove('dismissed');
      case 'owner':
        m['who'] = who;
        m.remove('dismissed');
      case 'not_task':
        m['dismissed'] = true;
      case 'project':
        m['project'] = project;
      default:
        throw ArgumentError('不认识的纠正：$kind');
    }
    // 换项目只记项目，不算确认：还留在待确认里，等定了是谁的 / 不是任务
    if (kind != 'project') {
      m['confirmed'] = true;
      m['fixed'] = kind == 'mine' ? 'owner' : kind;
    }
    t.scene.d[t.kind] = [for (final (i, x) in l.indexed) i == t.index ? m : x];
    await putScene(t.scene);
    await lib.addFix({
      'at': _isoTz(DateTime.now()),
      'by': '我',
      'src': '录音卡 App · 待确认',
      'rec': t.scene.stem,
      'scene': t.scene.id,
      'list': t.kind,
      't': '${m['t'] ?? ''}',
      'text': '${m['text'] ?? ''}',
      'said': '${m['said'] ?? ''}',
      'guess': {'who': guess},
      'fix': switch (kind) {
        'mine' => {'kind': 'owner', 'who': '我'},
        'owner' => {'kind': 'owner', 'who': who},
        'not_task' => {'kind': 'not_task'},
        _ => {'kind': 'project', 'project': project},
      },
    });
    return guess;
  }

  /// 手动改一段的类别：换成 [cat]、按新类别的模板重新整理（[note] 就是 Analyzer.note），再写回。
  /// 笔记文件跟着挪到新类别的文件夹；改成杂音就删掉笔记文件。整理失败时这段原样不动，错误照抛。
  Future<void> changeCategory(Scene s, String cat, Future<String> Function(Scene) note, {String subject = ''}) async {
    final before = Map<String, dynamic>.from(s.d);
    final oldCat = s.category, oldSubject = s.subject;
    s.d['category'] = cat;
    s.d['subject'] = cat == '现场调研' ? subject.trim() : '';
    try {
      s.d['body'] = await note(s);
    } catch (_) {
      s.d
        ..clear()
        ..addAll(before);
      rethrow;
    }
    if (oldCat == '现场调研' && oldSubject.isNotEmpty && (cat != oldCat || s.subject != oldSubject)) {
      await lib.forget(s.id, subject: oldSubject);
    }
    if (oldCat == '个人感悟' && cat != oldCat) await lib.forget(s.id, ideas: true);
    if (cat == noiseCat) {
      final f = s.d.remove('file') as String?;
      if (f != null && await File(f).exists()) await File(f).delete();
    }
    await putScene(s);
  }

  /// 同一条录音里排在 [s] 前面最近的一段（不算杂音）；没有就是 null。
  Scene? previousOf(Scene s) => _ordered(s.stem).where((x) => !x.noise && x.start.isBefore(s.start)).lastOrNull;

  /// 跟上一段合并（见 [mergeSpan]）。返回合好的那段。
  Future<Scene> mergeWithPrevious(Scene s, Future<String> Function(Scene) note) {
    final p = previousOf(s);
    if (p == null) throw StateError('这段前面没有能合并的段');
    return mergeSpan(p, s, note);
  }

  /// 整条录音当一段：从第一段到最后一段（不算头尾的杂音）全合起来。
  Future<Scene> mergeRecording(String stem, Future<String> Function(Scene) note) {
    final real = _ordered(stem).where((x) => !x.noise).toList();
    if (real.length < 2) throw StateError('这条录音只有一段');
    return mergeSpan(real.first, real.last, note);
  }

  /// 同一条录音里从 [first] 到 [last] 这几段（中间夹的杂音也算）合成一段，按合并后类别的模板重新整理（[note] 就是 Analyzer.note），
  /// 再写回：旧笔记文件删掉、写新的，每日 / 观点库 / 调研对象跟着更新。整理失败时原样不动，错误照抛。
  Future<Scene> mergeSpan(Scene first, Scene last, Future<String> Function(Scene) note) async {
    final stem = first.stem;
    final all = _ordered(stem);
    final i = all.indexWhere((x) => x.id == first.id), j = all.indexWhere((x) => x.id == last.id);
    if (i < 0 || j <= i) throw StateError('要合并的段不在同一条录音里，或者顺序不对');
    final span = all.sublist(i, j + 1);
    final m = Scene(mergeScenes([for (final x in span) x.d]), stem);
    m.d['body'] = await note(m);
    final res = readResult(stem);
    if (res == null) throw StateError('找不到这条录音的索引');
    final gone = {for (final x in span) x.id};
    res['scenes'] = [
      for (final x in all)
        if (x.id == first.id) m.d else if (!gone.contains(x.id)) x.d,
    ];
    await putResult(stem, res);
    return _scenes[stem]!.firstWhere((x) => x.id == m.id);
  }

  List<Scene> _ordered(String stem) => [...?_scenes[stem]]..sort((a, b) => a.start.compareTo(b.start));

  /// 一条录音的所有段（含杂音），整条拷贝逐字稿用。
  List<Scene> scenesOf(String stem) => [...?_scenes[stem]];
  Iterable<String> get stems => _scenes.keys; // 资料里有的所有录音

  /// 按 id 找一段（所有录音里找，含杂音）。
  Scene? sceneById(String id) {
    for (final l in _scenes.values) {
      for (final s in l) {
        if (s.id == id) return s;
      }
    }
    return null;
  }

  /// 所有场景（不含杂音），新的在前。
  List<Scene> get scenes {
    final all = [for (final l in _scenes.values) ...l.where((s) => !s.noise)];
    all.sort((a, b) => b.start.compareTo(a.start));
    return all;
  }

  /// 日期 → 那天的场景（按时间正序），日期新的在前。
  Map<String, List<Scene>> get days {
    final out = <String, List<Scene>>{};
    for (final s in scenes) {
      out.putIfAbsent(s.dayKey, () => []).add(s);
    }
    for (final l in out.values) {
      l.sort((a, b) => a.start.compareTo(b.start));
    }
    return out;
  }

  /// 成稿/ 里的文件（新的在前）。存了新的、或者要看外面改过的，先 [refreshDrafts]。
  List<Draft> get drafts => _drafts ??= hasLib ? listDrafts(lib) : [];

  void refreshDrafts() {
    _drafts = null;
    notifyListeners();
  }

  /// 正在路上的（还没出结果的）。
  List<Rec> get pending => recs.values.where((r) => r.stage != 'done' && r.stage != 'review' && r.stage != 'skipped').toList(); // 待你决定的不算在处理

  /// 类别 → 这一类的场景（新的在前），按 cats 的顺序，没有的类别不出现。
  Map<String, List<Scene>> get byCategory {
    final out = <String, List<Scene>>{};
    for (final c in cats) {
      final l = scenes.where((s) => s.category == c.key).toList();
      if (l.isNotEmpty) out[c.key] = l;
    }
    final other = scenes.where((s) => !cats.any((c) => c.key == s.category)).toList();
    if (other.isNotEmpty) out['其他'] = other;
    return out;
  }
}

/// 带时区的时间（2026-11-05T22:28:25+08:00）：纠正记录跟原型、台账一个口径。
String _isoTz(DateTime t) {
  final o = t.timeZoneOffset, sign = o.isNegative ? '-' : '+';
  String p(int n) => n.toString().padLeft(2, '0');
  return '${t.toIso8601String().substring(0, 19)}$sign${p(o.inHours.abs())}:${p(o.inMinutes.abs() % 60)}';
}
