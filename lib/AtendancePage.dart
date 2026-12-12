import 'dart:async';
import 'package:flutter/material.dart';
import 'package:iftiinshe/Service/api_service.dart';
import 'package:iftiinshe/models/student_model.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

class AttendancePage extends StatefulWidget {
  final String userRole;
  const AttendancePage({super.key, this.userRole = ''});

  @override
  State<AttendancePage> createState() => _AttendancePageState();
}

class _AttendancePageState extends State<AttendancePage> {
  // Tabs: 0 = Jadwalka Sabti-Khamiis, 1 = Hubi Maalinta, 2 = Warbixinta Bisha (Print)
  int _activeTab = 0;

  // Filters & Date State
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String? _selectedClass; // null = Dhammaan Fasallada
  DateTime _selectedDate = DateTime.now();
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  late DateTime _weekStartSaturday;

  // Data State
  List<String> _activeClasses = [];
  List<StudentModel> _allStudents = [];
  // Saved DB records: "${studentLower}||${classLower}||yyyy-MM-dd" -> {'status': 'Present'|'Absent', 'remarks': '...'}
  final Map<String, Map<String, String>> _attendanceMap = {};
  // Draft ticks/absences before pressing Kaydi (Save)
  final Map<String, Map<String, String>> _draftAttendance = {};
  // Fallback monthly summary when /report/range is not yet deployed: "${studentLower}||${classLower}" -> {'present': x, 'absent': y}
  final Map<String, Map<String, int>> _monthlyFallbackStats = {};
  bool _usingRangeEndpoint = false;
  final Set<String> _savingKeys = {};

  bool _isLoading = true;
  bool _isRefreshing = false;
  bool _isBulkSaving = false;

  bool get isUserRole => widget.userRole.trim().toLowerCase() == 'user';

  @override
  void initState() {
    super.initState();
    _selectedDate = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day);
    _weekStartSaturday = _saturdayOfWeek(_selectedDate);
    _initData();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  DateTime _saturdayOfWeek(DateTime d) {
    final clean = DateTime(d.year, d.month, d.day);
    final offset = (clean.weekday - DateTime.saturday + 7) % 7;
    return clean.subtract(Duration(days: offset));
  }

  List<DateTime> get _weekDays =>
      List.generate(6, (i) => _weekStartSaturday.add(Duration(days: i)));

  String _ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  String _norm(String v) => v.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

  String _cellKey(String studentName, String className, String ymd) =>
      '${_norm(studentName)}||${_norm(className)}||$ymd';

  String _studentKey(StudentModel s) => '${_norm(s.name)}||${_norm(s.className)}';

  Future<void> _initData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        ApiService.getAllClasses(),
        ApiService.getAllStudents(limit: 1000),
      ]);
      final classes = List<String>.from(results[0] as List<String>);
      final students = List<StudentModel>.from(results[1] as List<StudentModel>);

      final classSet = classes.map((c) => c.trim()).where((c) => c.isNotEmpty).toSet();
      for (final s in students) {
        if (s.className.trim().isNotEmpty) classSet.add(s.className.trim());
      }
      final sortedClasses = classSet.toList()..sort();

      students.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

      if (mounted) {
        setState(() {
          _activeClasses = sortedClasses;
          _allStudents = students;
        });
      }
      await _loadAttendanceWindow();
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadAttendanceWindow({bool showSpinner = false}) async {
    if (showSpinner && mounted) setState(() => _isRefreshing = true);

    // Hydrate cached attendance immediately so closing/reopening page never loses marks
    final cached = ApiService.readAttendanceCache();
    if (cached.isNotEmpty && _attendanceMap.isEmpty && mounted) {
      setState(() {
        _attendanceMap.addAll(cached);
      });
    }

    final monthStart = DateTime(_selectedMonth.year, _selectedMonth.month, 1);
    final monthEnd = DateTime(_selectedMonth.year, _selectedMonth.month + 1, 0);
    final weekEnd = _weekStartSaturday.add(const Duration(days: 5));

    DateTime fetchStart = monthStart.isBefore(_weekStartSaturday) ? monthStart : _weekStartSaturday;
    DateTime fetchEnd = monthEnd.isAfter(weekEnd) ? monthEnd : weekEnd;
    if (_selectedDate.isBefore(fetchStart)) fetchStart = _selectedDate;
    if (_selectedDate.isAfter(fetchEnd)) fetchEnd = _selectedDate;

    try {
      final rows = await ApiService.getAttendanceRange(
        _ymd(fetchStart),
        _ymd(fetchEnd),
        className: _selectedClass,
      );

      if (rows != null) {
        if (mounted) {
          setState(() {
            _usingRangeEndpoint = true;
            _monthlyFallbackStats.clear();
            for (final r in rows) {
              final sName = (r['student_name'] ?? '').toString();
              final cName = (r['class_name'] ?? '').toString();
              final dtRaw = (r['attendance_date'] ?? '').toString();
              final dt = dtRaw.length >= 10 ? dtRaw.substring(0, 10) : dtRaw;
              final status = (r['status'] ?? '').toString();
              final remarks = (r['remarks'] ?? '').toString();
              if (sName.isNotEmpty && dt.isNotEmpty) {
                _attendanceMap[_cellKey(sName, cName, dt)] = {
                  'status': status,
                  'remarks': remarks,
                };
              }
            }
            _isLoading = false;
            _isRefreshing = false;
          });
          ApiService.saveAttendanceCache(_attendanceMap);
        }
        return;
      }

      // Fallback against live endpoints (/report/daily & /report/monthly)
      final targetClasses = _selectedClass != null
          ? <String>[_selectedClass!]
          : List<String>.from(_activeClasses);
      final weekAndSelectedDates = <String>{
        _ymd(_selectedDate),
        ..._weekDays.map(_ymd),
      }.toList();
      final monthName = DateFormat('MMMM').format(_selectedMonth);
      final ym = DateFormat('yyyy-MM').format(_selectedMonth);

      final Map<String, Map<String, String>> nextMap = Map<String, Map<String, String>>.from(cached);
      final Map<String, Map<String, int>> nextMonthly = {};

      final dailyPairs = <(String cls, String dt)>[
        for (final dt in weekAndSelectedDates)
          for (final cls in targetClasses) (cls, dt),
      ];

      for (int i = 0; i < dailyPairs.length; i += 4) {
        final chunk = dailyPairs.sublist(i, (i + 4).clamp(0, dailyPairs.length));
        await Future.wait(chunk.map((pair) async {
          final dayRows = await ApiService.getDailyReport(pair.$1, pair.$2);
          for (final r in dayRows) {
            final sName = (r['student_name'] ?? '').toString();
            final cName = (r['class_name'] ?? pair.$1).toString();
            final status = (r['status'] ?? '').toString();
            final remarks = (r['remarks'] ?? '').toString();
            if (sName.isNotEmpty && status.isNotEmpty) {
              nextMap[_cellKey(sName, cName, pair.$2)] = {
                'status': status,
                'remarks': remarks,
              };
            }
          }
        }));
      }

      for (int i = 0; i < targetClasses.length; i += 4) {
        final chunk = targetClasses.sublist(i, (i + 4).clamp(0, targetClasses.length));
        await Future.wait(chunk.map((cls) async {
          final summaryRows = await ApiService.getMonthlyAttendanceSummary(
            cls,
            monthName,
            yearMonth: ym,
          );
          for (final r in summaryRows) {
            final sName = (r['student_name'] ?? '').toString();
            final p = int.tryParse((r['present_days'] ?? '0').toString()) ?? 0;
            final a = int.tryParse((r['absent_days'] ?? '0').toString()) ?? 0;
            if (sName.isNotEmpty) {
              final sk = '${_norm(sName)}||${_norm(cls)}';
              nextMonthly[sk] = {'present': p, 'absent': a};
            }
          }
        }));
      }

      if (mounted) {
        setState(() {
          _usingRangeEndpoint = false;
          _attendanceMap
            ..clear()
            ..addAll(nextMap);
          _monthlyFallbackStats
            ..clear()
            ..addAll(nextMonthly);
          _isLoading = false;
          _isRefreshing = false;
        });
        ApiService.saveAttendanceCache(_attendanceMap);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isRefreshing = false;
        });
      }
    }
  }

  List<StudentModel> get _classScopedStudents {
    if (_selectedClass == null) return _allStudents;
    final target = _selectedClass!.trim().toLowerCase();
    return _allStudents
        .where((s) => s.className.trim().toLowerCase() == target)
        .toList();
  }

  List<StudentModel> get _filteredStudents {
    final base = _classScopedStudents;
    if (_searchQuery.trim().isEmpty) return base;
    final q = _searchQuery.trim().toLowerCase();
    return base.where((s) {
      return s.name.toLowerCase().contains(q) ||
          s.idString.toLowerCase().contains(q) ||
          s.className.toLowerCase().contains(q);
    }).toList();
  }

  int _schoolDaysInMonth(DateTime month) {
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    int count = 0;
    for (int d = 1; d <= daysInMonth; d++) {
      final dt = DateTime(month.year, month.month, d);
      if (dt.weekday != DateTime.friday) count++;
    }
    return count;
  }

  Map<String, int> _studentMonthlyStats(StudentModel s) {
    final sk = _studentKey(s);
    if (!_usingRangeEndpoint && _monthlyFallbackStats.containsKey(sk)) {
      return _monthlyFallbackStats[sk]!;
    }
    final ym = DateFormat('yyyy-MM').format(_selectedMonth);
    final prefix = '$sk||$ym-';
    int present = 0;
    int absent = 0;
    _attendanceMap.forEach((k, v) {
      if (k.startsWith(prefix)) {
        if (v['status'] == 'Present') present++;
        if (v['status'] == 'Absent') absent++;
      }
    });
    return {'present': present, 'absent': absent};
  }

  Map<String, int> _overallMonthlyStats() {
    final visible = _filteredStudents;
    // Haddii hal arday la raadiyey -> soo bandhig tirada ardaygaas bishaas oo keliya
    if (visible.length == 1) {
      final st = _studentMonthlyStats(visible.first);
      final p = st['present'] ?? 0;
      final a = st['absent'] ?? 0;
      final rate = (p + a) == 0 ? 0 : ((p / (p + a)) * 100).round();
      return {'present': p, 'absent': a, 'rate': rate};
    }

    // Marka fasal ama dhammaan la eegayo -> xisaabi maalmaha bisha (oo aan dhaafin 27-31 casho, ha isku darin 132!)
    final ym = DateFormat('yyyy-MM').format(_selectedMonth);
    final scopedKeys = _classScopedStudents.map((s) => '${_studentKey(s)}||').toSet();
    final presentDates = <String>{};
    final absentDates = <String>{};
    int sumP = 0;
    int sumA = 0;

    for (final s in _classScopedStudents) {
      final st = _studentMonthlyStats(s);
      sumP += st['present'] ?? 0;
      sumA += st['absent'] ?? 0;
    }

    _attendanceMap.forEach((k, v) {
      final parts = k.split('||');
      if (parts.length == 3 && parts[2].startsWith('$ym-')) {
        final studentPrefix = '${parts[0]}||${parts[1]}||';
        if (_selectedClass == null || scopedKeys.contains(studentPrefix)) {
          if (v['status'] == 'Present') presentDates.add(parts[2]);
          if (v['status'] == 'Absent') absentDates.add(parts[2]);
        }
      }
    });

    int displayPresent = presentDates.length;
    int displayAbsent = absentDates.length;
    if (displayPresent == 0 && sumP > 0) {
      for (final s in _classScopedStudents) {
        final p = _studentMonthlyStats(s)['present'] ?? 0;
        if (p > displayPresent) displayPresent = p;
      }
    }
    if (displayAbsent == 0 && sumA > 0) {
      for (final s in _classScopedStudents) {
        final a = _studentMonthlyStats(s)['absent'] ?? 0;
        if (a > displayAbsent) displayAbsent = a;
      }
    }

    final rate = (sumP + sumA) == 0 ? 0 : ((sumP / (sumP + sumA)) * 100).round();
    return {'present': displayPresent, 'absent': displayAbsent, 'rate': rate};
  }

  String _somaliWeekdayLabel(DateTime d) {
    switch (d.weekday) {
      case DateTime.saturday:
        return 'Sabti';
      case DateTime.sunday:
        return 'Axad';
      case DateTime.monday:
        return 'Isniin';
      case DateTime.tuesday:
        return 'Talaado';
      case DateTime.wednesday:
        return 'Arbaco';
      case DateTime.thursday:
        return 'Khamiis';
      case DateTime.friday:
        return 'Jimce';
      default:
        return '';
    }
  }

  String _somaliWeekdayPill(DateTime d) {
    final som = _somaliWeekdayLabel(d);
    final eng = DateFormat('EEE').format(d);
    return '$som ($eng) ${DateFormat('dd/MM/yyyy').format(d)}';
  }

  String _studentCode(StudentModel s) {
    if (s.id != null) return 'ID-${s.id.toString().padLeft(3, '0')}';
    if (s.idString.isNotEmpty) return 'ID-${s.idString}';
    return 'Arday';
  }

  void _showAlreadyMarkedNotice(StudentModel s, DateTime day) {
    final label = '${_somaliWeekdayLabel(day)} ${DateFormat('dd/MM/yyyy').format(day)}';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('✓ Waa la xaadiriyey — ${s.name} ($label) mar labaad lama xaadirin karo'),
          backgroundColor: const Color(0xFF0284C7),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _onGridCellTap(StudentModel s, DateTime day) async {
    if (isUserRole) return;
    final ymd = _ymd(day);
    final key = _cellKey(s.name, s.className, ymd);

    // 1. Haddii hore looga save gareeyey DB-ga -> mar labaad lama xaadirin karo
    final savedEntry = _attendanceMap[key];
    if (savedEntry != null) {
      final savedRemarks = (savedEntry['remarks'] ?? '').trim();
      final savedStatus = savedEntry['status'] == 'Present' ? 'Joogay' : 'Maqnaa';
      final label = '${_somaliWeekdayLabel(day)} ${DateFormat('dd/MM/yyyy').format(day)}';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '✓ Waa la xaadiriyey — ${s.name} ($label: $savedStatus'
              '${savedRemarks.isNotEmpty ? " • Sababta: $savedRemarks" : ""}). Mar labaad lama xaadirin karo.',
            ),
            backgroundColor: const Color(0xFF0284C7),
            duration: const Duration(seconds: 3),
          ),
        );
      return;
    }

    // 2. Marka hore wax tik ah ma saarna -> guji si aad tik (Present) u saarto
    final draft = _draftAttendance[key];
    if (draft == null) {
      setState(() {
        _draftAttendance[key] = {
          'status': 'Present',
          'remarks': '',
          'studentName': s.name,
          'className': s.className,
          'date': ymd,
        };
      });
      return;
    }

    // 3. Marka tik-ga (Present) laga qaado -> Sababta uu ku maqnaa ha soo baxdo!
    if (draft['status'] == 'Present') {
      final reasonCtrl = TextEditingController();
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Sababta uu ku maqnaa',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Color(0xFFDC2626)),
              ),
              const SizedBox(height: 2),
              Text(
                '${s.name} • ${_somaliWeekdayPill(day)}',
                style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
            ],
          ),
          content: TextField(
            controller: reasonCtrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Sababta maqnaanshaha',
              hintText: 'Tusaale: Xanuun, Safar, Iwm...',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              prefixIcon: const Icon(Icons.edit_note, color: Color(0xFFDC2626)),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Ka noqo'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'clear'),
              child: const Text('Nadiifi (☐)', style: TextStyle(color: Color(0xFF64748B))),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
              ),
              onPressed: () => Navigator.pop(ctx, 'absent'),
              icon: const Icon(Icons.close_rounded, size: 17),
              label: const Text('Maqan (✕)'),
            ),
          ],
        ),
      );

      if (action == 'absent') {
        setState(() {
          _draftAttendance[key] = {
            'status': 'Absent',
            'remarks': reasonCtrl.text.trim(),
            'studentName': s.name,
            'className': s.className,
            'date': ymd,
          };
        });
      } else if (action == 'clear') {
        setState(() => _draftAttendance.remove(key));
      }
      return;
    }

    // 4. Haddii uu ku jiro draft 'Absent' -> dib ugu celi banaan (☐)
    setState(() => _draftAttendance.remove(key));
  }

  Future<void> _saveDraftAttendance() async {
    if (isUserRole || _draftAttendance.isEmpty || _isBulkSaving) return;

    final entriesToSave = _draftAttendance.entries.toList();
    final payload = <Map<String, dynamic>>[];

    for (final e in entriesToSave) {
      final v = e.value;
      final dt = DateTime.tryParse(v['date'] ?? '') ?? _selectedDate;
      payload.add({
        'name': v['studentName'] ?? '',
        'class_name': v['className'] ?? '',
        'date': v['date'] ?? _ymd(_selectedDate),
        'month': DateFormat('MMMM').format(dt),
        'isPresent': v['status'] == 'Present',
        'remarks': v['status'] == 'Absent' ? (v['remarks'] ?? '') : '',
      });
    }

    setState(() => _isBulkSaving = true);
    final res = await ApiService.submitAttendanceBatch(payload);
    final ok = res['ok'] == true;

    if (mounted) {
      if (ok) {
        setState(() {
          for (final e in entriesToSave) {
            final v = e.value;
            final st = v['status'] ?? 'Present';
            final rem = v['remarks'] ?? '';
            final sName = v['studentName'] ?? '';
            final cName = v['className'] ?? '';
            final dtStr = v['date'] ?? '';
            _attendanceMap[e.key] = {'status': st, 'remarks': rem};
            _draftAttendance.remove(e.key);

            final parsedDt = DateTime.tryParse(dtStr);
            if (!_usingRangeEndpoint &&
                parsedDt != null &&
                parsedDt.year == _selectedMonth.year &&
                parsedDt.month == _selectedMonth.month) {
              final sk = '${_norm(sName)}||${_norm(cName)}';
              final cur = Map<String, int>.from(_monthlyFallbackStats[sk] ?? {'present': 0, 'absent': 0});
              if (st == 'Present') {
                cur['present'] = (cur['present'] ?? 0) + 1;
              } else {
                cur['absent'] = (cur['absent'] ?? 0) + 1;
              }
              _monthlyFallbackStats[sk] = cur;
            }
          }
          _isBulkSaving = false;
        });
        ApiService.saveAttendanceCache(_attendanceMap);

        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('✓ ${entriesToSave.length} arday waa la kaydiyey — Waa la xaadiriyey!'),
              backgroundColor: const Color(0xFF16A34A),
              duration: const Duration(seconds: 3),
            ),
          );
      } else {
        setState(() => _isBulkSaving = false);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Kaydinta way fashilantay, fadlan hubi internet-ka oo isku day mar kale'),
              backgroundColor: Colors.red,
            ),
          );
      }
    }
  }

  Future<void> _setStudentStatusForDay(
    StudentModel s,
    DateTime day, {
    required String? status, // 'Present' or 'Absent'
    String remarks = '',
  }) async {
    if (isUserRole || status == null) return;
    final ymd = _ymd(day);
    final key = _cellKey(s.name, s.className, ymd);

    // Mar labaad lama xaadirin karo
    if (_attendanceMap[key] != null) {
      _showAlreadyMarkedNotice(s, day);
      return;
    }

    setState(() {
      _savingKeys.add(key);
      _attendanceMap[key] = {'status': status, 'remarks': remarks};
      if (!_usingRangeEndpoint &&
          day.year == _selectedMonth.year &&
          day.month == _selectedMonth.month) {
        final sk = '${s.name.trim().toLowerCase()}||${s.className.trim().toLowerCase()}';
        final cur = Map<String, int>.from(_monthlyFallbackStats[sk] ?? {'present': 0, 'absent': 0});
        if (status == 'Present') {
          cur['present'] = (cur['present'] ?? 0) + 1;
        } else {
          cur['absent'] = (cur['absent'] ?? 0) + 1;
        }
        _monthlyFallbackStats[sk] = cur;
      }
    });

    final res = await ApiService.submitAttendanceBatch(
      [
        {
          'name': s.name,
          'class_name': s.className,
          'date': ymd,
          'month': DateFormat('MMMM').format(day),
          'isPresent': status == 'Present',
          'remarks': status == 'Absent' ? remarks : '',
        }
      ],
      className: s.className,
      month: DateFormat('MMMM').format(day),
      date: ymd,
    );

    final ok = res['ok'] == true;
    final savedCount = (res['savedCount'] as int?) ?? 0;
    final alreadyCount = (res['alreadyMarkedCount'] as int?) ?? 0;

    if (mounted) {
      setState(() {
        _savingKeys.remove(key);
        if (!ok) {
          _attendanceMap.remove(key);
        }
      });

      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Kaydinta way fashilantay, fadlan isku day mar kale'),
            backgroundColor: Colors.red,
          ),
        );
      } else if (alreadyCount > 0 && savedCount == 0) {
        _showAlreadyMarkedNotice(s, day);
      } else {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('✓ ${s.name}: Waa la xaadiriyey (${status == 'Present' ? 'Joogay' : 'Maqnaa'})'),
              backgroundColor: const Color(0xFF16A34A),
              duration: const Duration(seconds: 2),
            ),
          );
      }
    }
  }

  Future<void> _markAllForDay(DateTime day, {bool present = true}) async {
    if (isUserRole) return;
    final students = _filteredStudents;
    if (students.isEmpty) return;

    final ymd = _ymd(day);

    // Kaliya calaamadee ardayda aan hore looga xaadirin (DB) ee banaan
    final notSavedYet = students
        .where((s) => _attendanceMap[_cellKey(s.name, s.className, ymd)] == null)
        .toList();

    if (notSavedYet.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '✓ Maalintan (${_somaliWeekdayLabel(day)} ${DateFormat('dd/MM').format(day)}) dhammaan ardayda waa la xaadiriyey!',
            ),
            backgroundColor: const Color(0xFF0284C7),
            duration: const Duration(seconds: 2),
          ),
        );
      return;
    }

    int count = 0;
    setState(() {
      for (final s in notSavedYet) {
        final key = _cellKey(s.name, s.className, ymd);
        if (_draftAttendance[key] == null) {
          _draftAttendance[key] = {
            'status': present ? 'Present' : 'Absent',
            'remarks': '',
            'studentName': s.name,
            'className': s.className,
            'date': ymd,
          };
          count++;
        }
      }
    });

    if (count == 0) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Ardayda weli lama kaydin — riix "Kaydi Xaadiriska" si aad u kaydiso'),
            backgroundColor: Color(0xFF2563EB),
            duration: Duration(seconds: 2),
          ),
        );
    } else {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '✓ $count arday tik ayaa la saaray (${_somaliWeekdayLabel(day)}). Riix "Kaydi Xaadiriska" si aad u save gareyso.',
            ),
            backgroundColor: const Color(0xFF16A34A),
            duration: const Duration(seconds: 3),
          ),
        );
    }
  }

  Future<void> _pickSingleDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2023),
      lastDate: DateTime(2032),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = DateTime(picked.year, picked.month, picked.day);
        _selectedMonth = DateTime(picked.year, picked.month, 1);
        _weekStartSaturday = _saturdayOfWeek(_selectedDate);
      });
      await _loadAttendanceWindow(showSpinner: true);
    }
  }

  Future<void> _pickMonthDialog() async {
    int tempYear = _selectedMonth.year;
    final months = List.generate(12, (i) => i + 1);

    final result = await showDialog<DateTime>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Dooro Bisha',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
              ),
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left),
                    onPressed: () => setDlgState(() => tempYear--),
                  ),
                  Text(
                    '$tempYear',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right),
                    onPressed: () => setDlgState(() => tempYear++),
                  ),
                ],
              ),
            ],
          ),
          content: SizedBox(
            width: 320,
            child: GridView.count(
              shrinkWrap: true,
              crossAxisCount: 3,
              childAspectRatio: 2.1,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              children: months.map((m) {
                final dt = DateTime(tempYear, m, 1);
                final isSelected =
                    tempYear == _selectedMonth.year && m == _selectedMonth.month;
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => Navigator.pop(ctx, dt),
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0xFF2563EB)
                          : const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      DateFormat('MMM').format(dt),
                      style: TextStyle(
                        color: isSelected ? Colors.white : const Color(0xFF1E293B),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );

    if (result != null) {
      setState(() {
        _selectedMonth = result;
        final daysInNewMonth = DateTime(result.year, result.month + 1, 0).day;
        final clampedDay = _selectedDate.day.clamp(1, daysInNewMonth);
        _selectedDate = DateTime(result.year, result.month, clampedDay);
        _weekStartSaturday = _saturdayOfWeek(_selectedDate);
      });
      await _loadAttendanceWindow(showSpinner: true);
    }
  }

  void _resetToToday() {
    final now = DateTime.now();
    setState(() {
      _selectedDate = DateTime(now.year, now.month, now.day);
      _selectedMonth = DateTime(now.year, now.month, 1);
      _weekStartSaturday = _saturdayOfWeek(_selectedDate);
    });
    _loadAttendanceWindow(showSpinner: true);
  }

  void _shiftWeek(int deltaDays) {
    setState(() {
      _weekStartSaturday = _weekStartSaturday.add(Duration(days: deltaDays));
      _selectedDate = _weekStartSaturday;
      _selectedMonth = DateTime(_weekStartSaturday.year, _weekStartSaturday.month, 1);
    });
    _loadAttendanceWindow(showSpinner: true);
  }

  Future<void> _printAttendancePdf() async {
    final students = _filteredStudents;
    final weekDays = _weekDays;
    final stats = _overallMonthlyStats();
    final totalP = stats['present'] ?? 0;
    final totalA = stats['absent'] ?? 0;
    final pct = (totalP + totalA) == 0 ? 0 : ((totalP / (totalP + totalA)) * 100).round();
    final classLabel = _selectedClass ?? 'Dhammaan Fasallada';
    final monthLabel = DateFormat('MMMM yyyy').format(_selectedMonth);
    final weekRangeLabel =
        'Sabti ${DateFormat('dd/MM').format(weekDays.first)} - Khamiis ${DateFormat('dd/MM').format(weekDays.last)}';

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(20),
        build: (ctx) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'WARBIXINTA XAADIRISKA ARDAYDA',
                    style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    'Fasalka: $classLabel   |   Bisha: $monthLabel   |   Todobaadka: $weekRangeLabel',
                    style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
                  ),
                ],
              ),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: pw.BoxDecoration(
                  color: PdfColors.blue50,
                  borderRadius: pw.BorderRadius.circular(6),
                  border: pw.Border.all(color: PdfColors.blue200),
                ),
                child: pw.Text(
                  'Joogay: $totalP casho  |  Maqnaa: $totalA casho  |  Heerka: $pct%',
                  style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 12),
          pw.Table.fromTextArray(
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.blue800),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            cellAlignment: pw.Alignment.center,
            headerAlignment: pw.Alignment.center,
            columnWidths: _activeTab == 2
                ? {
                    0: const pw.FixedColumnWidth(26),
                    1: const pw.FlexColumnWidth(2.6),
                    2: const pw.FlexColumnWidth(1.2),
                    3: const pw.FlexColumnWidth(1),
                    4: const pw.FlexColumnWidth(1),
                    5: const pw.FlexColumnWidth(0.9),
                  }
                : {
                    0: const pw.FixedColumnWidth(24),
                    1: const pw.FlexColumnWidth(2.4),
                    2: const pw.FlexColumnWidth(0.9),
                    3: const pw.FixedColumnWidth(44),
                    4: const pw.FixedColumnWidth(44),
                    5: const pw.FixedColumnWidth(44),
                    6: const pw.FixedColumnWidth(44),
                    7: const pw.FixedColumnWidth(44),
                    8: const pw.FixedColumnWidth(44),
                    9: const pw.FixedColumnWidth(58),
                    10: const pw.FixedColumnWidth(58),
                    11: const pw.FixedColumnWidth(36),
                  },
            headers: _activeTab == 2
                ? ['#', 'Ardayga', 'Fasalka', 'Joogay (Bishan)', 'Maqnaa (Bishan)', '%']
                : [
                    '#',
                    'Ardayga',
                    'Fasalka',
                    ...weekDays.map((d) => '${_somaliWeekdayLabel(d)}\n${DateFormat('dd/MM').format(d)}'),
                    'Joogay\n(Bishan)',
                    'Maqnaa\n(Bishan)',
                    '%',
                  ],
            data: List.generate(students.length, (idx) {
              final s = students[idx];
              final st = _studentMonthlyStats(s);
              final p = st['present'] ?? 0;
              final a = st['absent'] ?? 0;
              final spct = (p + a) == 0 ? 0 : ((p / (p + a)) * 100).round();

              if (_activeTab == 2) {
                return [
                  '${idx + 1}',
                  s.name,
                  s.className,
                  '$p casho',
                  '$a casho',
                  '$spct%',
                ];
              }

              final dayCells = weekDays.map((d) {
                final v = _attendanceMap[_cellKey(s.name, s.className, _ymd(d))]?['status'];
                if (v == 'Present') return 'P';
                if (v == 'Absent') return 'X';
                return '-';
              }).toList();

              return [
                '${idx + 1}',
                s.name,
                s.className,
                ...dayCells,
                '$p casho',
                '$a casho',
                '$spct%',
              ];
            }),
          ),
        ],
      ),
    );

    await Printing.layoutPdf(
      onLayout: (format) async => doc.save(),
      name: 'xaadiris_${DateFormat('yyyy_MM').format(_selectedMonth)}.pdf',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F7FB),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFF2563EB)))
          : LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final isMobile = width < 760;
                return RefreshIndicator(
                  onRefresh: () => _loadAttendanceWindow(showSpinner: true),
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.symmetric(
                      horizontal: isMobile ? 12 : 20,
                      vertical: 14,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildTopInfoAndPrintRow(isMobile),
                        const SizedBox(height: 12),
                        _buildFilterCard(width),
                        const SizedBox(height: 14),
                        _buildTabStrip(isMobile),
                        const SizedBox(height: 14),
                        _buildKpiCards(width),
                        const SizedBox(height: 14),
                        if (_activeTab == 0) ...[
                          _buildWeekNavAndLegend(isMobile),
                          const SizedBox(height: 12),
                          _buildWeeklyGridCard(),
                        ] else if (_activeTab == 1) ...[
                          _buildDailyCheckView(isMobile),
                        ] else ...[
                          _buildMonthlyReportView(isMobile),
                        ],
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: (_draftAttendance.isNotEmpty && !isUserRole)
          ? FloatingActionButton.extended(
              onPressed: _isBulkSaving ? null : _saveDraftAttendance,
              backgroundColor: const Color(0xFF16A34A),
              foregroundColor: Colors.white,
              icon: _isBulkSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_done_outlined),
              label: Text(
                'Kaydi Xaadiriska (${_draftAttendance.length})',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            )
          : null,
    );
  }

  Widget _buildTopInfoAndPrintRow(bool isMobile) {
    final subtitle = Text(
      'Taariikhda & Bisha si toos ah (Automatic) ayay u soo baxaan maalin walba — Dooro ama Tick saar, ka dibna daabac',
      style: TextStyle(
        color: const Color(0xFF64748B),
        fontSize: isMobile ? 12 : 12.5,
        height: 1.35,
      ),
    );

    final printBtn = ElevatedButton.icon(
      onPressed: _printAttendancePdf,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF2563EB),
        foregroundColor: Colors.white,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      icon: const Icon(Icons.print_outlined, size: 17),
      label: const Text(
        'Daabac (Print)',
        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
      ),
    );

    final onlineBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFDCFCE7),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF86EFAC)),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 8, color: Color(0xFF16A34A)),
          SizedBox(width: 6),
          Text(
            'Online • Kaydinta Diyaar',
            style: TextStyle(
              color: Color(0xFF15803D),
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );

    final resetBtn = !isUserRole
        ? OutlinedButton.icon(
            onPressed: _isBulkSaving ? null : _confirmAndResetAllAttendance,
            style: OutlinedButton.styleFrom(
              backgroundColor: const Color(0xFFFEF2F2),
              foregroundColor: const Color(0xFFDC2626),
              side: const BorderSide(color: Color(0xFFFCA5A5)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: const Icon(Icons.restart_alt_rounded, size: 17),
            label: const Text(
              'All Reset',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
            ),
          )
        : null;

    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          subtitle,
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              onlineBadge,
              if (resetBtn != null) resetBtn,
              printBtn,
              if (_isRefreshing || _isBulkSaving)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: subtitle),
        const SizedBox(width: 12),
        if (_isRefreshing || _isBulkSaving)
          const Padding(
            padding: EdgeInsets.only(right: 10),
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        onlineBadge,
        if (_draftAttendance.isNotEmpty && !isUserRole) ...[
          const SizedBox(width: 10),
          ElevatedButton.icon(
            onPressed: _isBulkSaving ? null : _saveDraftAttendance,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF16A34A),
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: const Icon(Icons.save_outlined, size: 17),
            label: Text(
              'Kaydi (${_draftAttendance.length})',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
            ),
          ),
        ],
        if (resetBtn != null) ...[
          const SizedBox(width: 8),
          resetBtn,
        ],
        const SizedBox(width: 10),
        printBtn,
      ],
    );
  }

  Future<void> _confirmAndResetAllAttendance() async {
    if (isUserRole) return;
    final ym = DateFormat('yyyy-MM').format(_selectedMonth);
    final monthLabel = DateFormat('MMMM yyyy').format(_selectedMonth);

    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFDC2626), size: 26),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'All Reset — Dhammaan Fasallada',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Marka ay bishu dhammaato waxaad halkan ka tirtiri kartaa xogta xaadiriska dhammaan fasallada ($monthLabel ama dhammaan bilaha oo dhan).',
              style: const TextStyle(fontSize: 13, color: Color(0xFF475569), height: 1.4),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFCA5A5)),
              ),
              child: const Text(
                'Fiiro gaar ah: Xogta la reset gareeyo dib looma soo celin karo.',
                style: TextStyle(fontSize: 12, color: Color(0xFFB91C1C), fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Ka noqo'),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFD97706),
              side: const BorderSide(color: Color(0xFFFCD34D)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
            ),
            onPressed: () => Navigator.pop(ctx, 'month'),
            child: Text('Reset Bisha ($ym)'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
            ),
            onPressed: () => Navigator.pop(ctx, 'all'),
            icon: const Icon(Icons.delete_sweep_outlined, size: 17),
            label: const Text('All Reset (Dhammaan)'),
          ),
        ],
      ),
    );

    if (choice != 'month' && choice != 'all') return;

    setState(() => _isBulkSaving = true);
    final res = await ApiService.resetAllAttendance(
      yearMonth: choice == 'month' ? ym : null,
    );
    final ok = res['ok'] == true;
    final statusCode = (res['statusCode'] as int?) ?? 0;

    if (mounted) {
      if (ok) {
        setState(() {
          if (choice == 'month') {
            _attendanceMap.removeWhere((k, _) {
              final parts = k.split('||');
              return parts.length == 3 && parts[2].startsWith('$ym-');
            });
            _draftAttendance.removeWhere((k, _) {
              final parts = k.split('||');
              return parts.length == 3 && parts[2].startsWith('$ym-');
            });
            _monthlyFallbackStats.clear();
          } else {
            _attendanceMap.clear();
            _draftAttendance.clear();
            _monthlyFallbackStats.clear();
          }
          _isBulkSaving = false;
        });
        ApiService.clearAttendanceCache(yearMonth: choice == 'month' ? ym : null);
        await _loadAttendanceWindow(showSpinner: true);
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  choice == 'month'
                      ? '✓ Xaadiriska bisha $monthLabel ee dhammaan fasallada waa la reset gareeyey!'
                      : '✓ All Reset: Dhammaan fasallada xaadiriskooda waa la tirtiray!',
                ),
                backgroundColor: const Color(0xFF16A34A),
                duration: const Duration(seconds: 3),
              ),
            );
        }
      } else {
        setState(() => _isBulkSaving = false);
        final msg = statusCode == 404
            ? 'Server-ka (Render) weli ma uusan cusboonaysiin (/api/attendance/reset -> 404). Fadlan Render Dashboard ka samee Manual Deploy -> Deploy latest commit.'
            : 'Reset-ka wuu fashilmay (HTTP $statusCode), fadlan isku day mar kale';
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(msg),
              backgroundColor: Colors.red,
              duration: const Duration(seconds: 5),
            ),
          );
      }
    }
  }

  Widget _buildFilterCard(double width) {
    final isMobile = width < 680;
    final isMedium = width >= 680 && width < 1080;
    final fieldHeight = 38.0;

    Widget labelWithIcon(IconData icon, String text) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: const Color(0xFF2563EB)),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E293B),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final searchField = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        labelWithIcon(Icons.search, 'Raadi Arday'),
        SizedBox(
          height: fieldHeight,
          child: TextField(
            controller: _searchController,
            onChanged: (v) => setState(() => _searchQuery = v),
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF0F172A)),
            decoration: InputDecoration(
              hintText: 'Raadi magac ama ID...',
              hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
              filled: true,
              fillColor: Colors.white,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFF2563EB), width: 1.4),
              ),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
            ),
          ),
        ),
      ],
    );

    final dateBox = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        labelWithIcon(Icons.calendar_today_outlined, 'Maalinta (Auto / Dooro)'),
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _pickSingleDate,
          child: Container(
            height: fieldHeight,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    DateFormat('MM/dd/yyyy').format(_selectedDate),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF0F172A)),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.calendar_today, size: 14, color: Color(0xFF475569)),
              ],
            ),
          ),
        ),
      ],
    );

    final monthBox = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        labelWithIcon(Icons.event_note_outlined, 'Bisha (Month)'),
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _pickMonthDialog,
          child: Container(
            height: fieldHeight,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    DateFormat('MMMM yyyy').format(_selectedMonth),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF0F172A)),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.calendar_today, size: 14, color: Color(0xFF475569)),
              ],
            ),
          ),
        ),
      ],
    );

    final classDropdown = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        labelWithIcon(Icons.school_outlined, 'Fasalka'),
        Container(
          height: fieldHeight,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String?>(
              isExpanded: true,
              value: _selectedClass,
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF0F172A)),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text(
                    'Dhammaan Fasallada',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ..._activeClasses.map(
                  (c) => DropdownMenuItem<String?>(
                    value: c,
                    child: Text(c, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ],
              onChanged: (val) {
                setState(() => _selectedClass = val);
                _loadAttendanceWindow(showSpinner: true);
              },
            ),
          ),
        ),
      ],
    );

    final todayBtn = SizedBox(
      height: fieldHeight,
      child: OutlinedButton.icon(
        onPressed: _resetToToday,
        style: OutlinedButton.styleFrom(
          backgroundColor: const Color(0xFFF8FAFC),
          foregroundColor: const Color(0xFF1E293B),
          side: const BorderSide(color: Color(0xFFCBD5E1)),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        icon: const Icon(Icons.today_outlined, size: 15, color: Color(0xFF2563EB)),
        label: const Text(
          'Maanta (Auto)',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ),
    );

    final datePill = Container(
      height: fieldHeight,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFBFDBFE)),
      ),
      child: Text(
        _somaliWeekdayPill(_selectedDate),
        style: const TextStyle(
          color: Color(0xFF1D4ED8),
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withOpacity(0.03),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: isMobile
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                searchField,
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: dateBox),
                    const SizedBox(width: 10),
                    Expanded(child: monthBox),
                  ],
                ),
                const SizedBox(height: 10),
                classDropdown,
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [todayBtn, datePill],
                ),
              ],
            )
          : isMedium
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(flex: 2, child: searchField),
                        const SizedBox(width: 12),
                        Expanded(flex: 2, child: dateBox),
                        const SizedBox(width: 12),
                        Expanded(flex: 2, child: monthBox),
                        const SizedBox(width: 12),
                        Expanded(flex: 2, child: classDropdown),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.end,
                      children: [todayBtn, datePill],
                    ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(flex: 2, child: searchField),
                    const SizedBox(width: 12),
                    Expanded(flex: 2, child: dateBox),
                    const SizedBox(width: 12),
                    Expanded(flex: 2, child: monthBox),
                    const SizedBox(width: 12),
                    Expanded(flex: 2, child: classDropdown),
                    const SizedBox(width: 14),
                    todayBtn,
                    const SizedBox(width: 8),
                    datePill,
                  ],
                ),
    );
  }

  Widget _buildTabStrip(bool isMobile) {
    final tabs = [
      (0, Icons.calendar_view_week_rounded, 'Jadwalka Sabti–Khamiis'),
      (1, Icons.search, 'Hubi Maalinta (${_ymd(_selectedDate)})'),
      (2, Icons.insert_chart_outlined_rounded, 'Warbixinta Bisha (Print)'),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: const Color(0xFFE2E8F0).withOpacity(0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: tabs.map((t) {
          final isActive = _activeTab == t.$1;
          return InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _activeTab = t.$1),
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: isMobile ? 12 : 16,
                vertical: 9,
              ),
              decoration: BoxDecoration(
                color: isActive ? Colors.white : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: isActive
                    ? Border.all(color: const Color(0xFFBFDBFE))
                    : null,
                boxShadow: isActive
                    ? [
                        BoxShadow(
                          color: const Color(0xFF0F172A).withOpacity(0.05),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    t.$2,
                    size: 16,
                    color: isActive ? const Color(0xFF1D4ED8) : const Color(0xFF475569),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    t.$3,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: isActive ? FontWeight.w700 : FontWeight.w600,
                      color: isActive ? const Color(0xFF1D4ED8) : const Color(0xFF475569),
                    ),
                  ),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildKpiCards(double width) {
    final stats = _overallMonthlyStats();
    final present = stats['present'] ?? 0;
    final absent = stats['absent'] ?? 0;
    final rate = stats['rate'] ?? ((present + absent) == 0 ? 0 : ((present / (present + absent)) * 100).round());
    final ym = DateFormat('yyyy-MM').format(_selectedMonth);
    final schoolDays = _schoolDaysInMonth(_selectedMonth);

    final cards = [
      _kpiCard(
        gradient: const [Color(0xFF22C55E), Color(0xFF10B981)],
        icon: Icons.check_box_rounded,
        title: 'Joogay Bishan ($ym)',
        value: '$present casho',
        subtitle: 'Wadarta maalmaha la xaadiray',
      ),
      _kpiCard(
        gradient: const [Color(0xFFF97316), Color(0xFFF59E0B)],
        icon: Icons.close_rounded,
        iconBgColor: const Color(0xFFEF4444),
        title: 'Maqnaa Bishan',
        value: '$absent casho',
        subtitle: 'Wadarta maalmaha la maqnaa',
      ),
      _kpiCard(
        gradient: const [Color(0xFF3B82F6), Color(0xFF0284C7)],
        icon: Icons.bar_chart_rounded,
        title: 'Heerka Xaadiriska Bisha',
        value: '$rate%',
        subtitle: 'Maalmaha waxbarashada: $schoolDays casho',
      ),
    ];

    if (width < 760) {
      return Column(
        children: [
          cards[0],
          const SizedBox(height: 10),
          cards[1],
          const SizedBox(height: 10),
          cards[2],
        ],
      );
    }

    return Row(
      children: [
        Expanded(child: cards[0]),
        const SizedBox(width: 14),
        Expanded(child: cards[1]),
        const SizedBox(width: 14),
        Expanded(child: cards[2]),
      ],
    );
  }

  Widget _kpiCard({
    required List<Color> gradient,
    required IconData icon,
    required String title,
    required String value,
    required String subtitle,
    Color? iconBgColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: gradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: gradient.first.withOpacity(0.24),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.22),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              icon,
              color: iconBgColor ?? Colors.white,
              size: 24,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.92),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.88),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeekNavAndLegend(bool isMobile) {
    final days = _weekDays;
    final rangeLabel =
        'Sabti ${DateFormat('dd/MM').format(days.first)} – Khamiis ${DateFormat('dd/MM').format(days.last)}';

    final navRow = Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton(
          onPressed: () => _shiftWeek(-7),
          style: OutlinedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: const Color(0xFF1E293B),
            side: const BorderSide(color: Color(0xFFE2E8F0)),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: const Text('◄ Todobaadkii Hore', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFBFDBFE)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.date_range_outlined, size: 15, color: Color(0xFF2563EB)),
              const SizedBox(width: 6),
              Text(
                rangeLabel,
                style: const TextStyle(
                  color: Color(0xFF1E3A8A),
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        OutlinedButton(
          onPressed: () => _shiftWeek(7),
          style: OutlinedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: const Color(0xFF1E293B),
            side: const BorderSide(color: Color(0xFFE2E8F0)),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: const Text('Todobaadka Xiga ►', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ),
      ],
    );

    final legend = Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text('✓', style: TextStyle(color: Color(0xFF16A34A), fontWeight: FontWeight.bold, fontSize: 13)),
        const Text('Joogay', style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
        const Text('|', style: TextStyle(color: Color(0xFFCBD5E1))),
        const Text('✕', style: TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.bold, fontSize: 13)),
        const Text('Maqnaa', style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
        const Text('|', style: TextStyle(color: Color(0xFFCBD5E1))),
        const Icon(Icons.check_box_outline_blank, size: 14, color: Color(0xFF94A3B8)),
        const Text('Dhawriman', style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
        const Text('|', style: TextStyle(color: Color(0xFFCBD5E1))),
        const Text('Guji si aad tick u saarto', style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
      ],
    );

    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [navRow, legend],
      ),
    );
  }

  Widget _buildWeeklyGridCard() {
    final students = _filteredStudents;
    final days = _weekDays;
    final selectedYmd = _ymd(_selectedDate);

    if (students.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(36),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: const Column(
          children: [
            Icon(Icons.groups_outlined, size: 42, color: Color(0xFF94A3B8)),
            SizedBox(height: 10),
            Text(
              'Arday lama helin fasalkan ama raadintaada',
              style: TextStyle(color: Color(0xFF64748B), fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withOpacity(0.03),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            final tableWidth = constraints.maxWidth < 940 ? 940.0 : constraints.maxWidth;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: tableWidth,
                child: Column(
                  children: [
                    // Header Row
                    Container(
                      decoration: const BoxDecoration(
                        color: Color(0xFFF8FAFC),
                        border: Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 210,
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            child: const Text(
                              'Ardayga',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5,
                                color: Color(0xFF334155),
                              ),
                            ),
                          ),
                          ...days.map((d) {
                            final isSelectedDay = _ymd(d) == selectedYmd;
                            return Expanded(
                              child: Container(
                                color: isSelectedDay ? const Color(0xFFEFF6FF) : Colors.transparent,
                                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                                child: Column(
                                  children: [
                                    Text(
                                      _somaliWeekdayLabel(d),
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12,
                                        color: isSelectedDay
                                            ? const Color(0xFF1D4ED8)
                                            : const Color(0xFF1E293B),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      DateFormat('dd/MM').format(d),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: isSelectedDay
                                            ? const Color(0xFF2563EB)
                                            : const Color(0xFF64748B),
                                      ),
                                    ),
                                    if (!isUserRole) ...[
                                      const SizedBox(height: 4),
                                      Builder(
                                        builder: (_) {
                                          final dYmd = _ymd(d);
                                          final allDayMarked = students.isNotEmpty &&
                                              students.every((s) =>
                                                  _attendanceMap[_cellKey(s.name, s.className, dYmd)] != null);
                                          return InkWell(
                                            borderRadius: BorderRadius.circular(6),
                                            onTap: _isBulkSaving
                                                ? null
                                                : () => _markAllForDay(d, present: true),
                                            child: Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                              child: Text(
                                                allDayMarked ? '✓ Waa la xaadiriyey' : '✓ Dhammaan',
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: allDayMarked ? 9.5 : 10.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: allDayMarked
                                                      ? const Color(0xFF16A34A)
                                                      : (isSelectedDay
                                                          ? const Color(0xFF1D4ED8)
                                                          : const Color(0xFF2563EB)),
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          }),
                          const SizedBox(
                            width: 105,
                            child: Center(
                              child: Text(
                                'Joogay (Bishan)',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: Color(0xFF334155),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(
                            width: 105,
                            child: Center(
                              child: Text(
                                'Maqnaa (Bishan)',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: Color(0xFF334155),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(
                            width: 64,
                            child: Center(
                              child: Text(
                                '%',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: Color(0xFF334155),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Student Rows
                    ...List.generate(students.length, (index) {
                      final s = students[index];
                      final st = _studentMonthlyStats(s);
                      final pCount = st['present'] ?? 0;
                      final aCount = st['absent'] ?? 0;
                      final pct = (pCount + aCount) == 0
                          ? 0
                          : ((pCount / (pCount + aCount)) * 100).round();

                      return Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          border: Border(
                            bottom: BorderSide(
                              color: index == students.length - 1
                                  ? Colors.transparent
                                  : const Color(0xFFF1F5F9),
                            ),
                          ),
                        ),
                        child: IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Ardayga cell
                              Container(
                                width: 210,
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      s.name,
                                      style: const TextStyle(
                                        color: Color(0xFF1E3A8A),
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12.5,
                                        height: 1.25,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      '${_studentCode(s)} • Fasalka ${s.className}',
                                      style: const TextStyle(
                                        color: Color(0xFF64748B),
                                        fontSize: 10.8,
                                      ),
                                    ),
                                    if (_attendanceMap[_cellKey(s.name, s.className, selectedYmd)] != null) ...[
                                      const SizedBox(height: 3),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFDCFCE7),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: const Text(
                                          '✓ Waa la xaadiriyey',
                                          style: TextStyle(
                                            color: Color(0xFF15803D),
                                            fontSize: 9.8,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              // 6 Day Ticks
                              ...days.map((d) {
                                final dYmd = _ymd(d);
                                final isSelectedDay = dYmd == selectedYmd;
                                final key = _cellKey(s.name, s.className, dYmd);
                                final savedStatus = _attendanceMap[key]?['status'];
                                final draftEntry = _draftAttendance[key];
                                final status = savedStatus ?? draftEntry?['status'];
                                final isDraft = savedStatus == null && draftEntry != null;
                                final isSaving = _savingKeys.contains(key);

                                return Expanded(
                                  child: Container(
                                    color: isSelectedDay
                                        ? const Color(0xFFEFF6FF)
                                        : Colors.transparent,
                                    alignment: Alignment.center,
                                    padding: const EdgeInsets.symmetric(vertical: 10),
                                    child: Tooltip(
                                      message: savedStatus != null
                                          ? 'Waa la xaadiriyey'
                                          : isDraft
                                              ? (status == 'Present'
                                                  ? 'Guji si aad tick-ga uga qaaddo oo sababta u qorto'
                                                  : 'Maqnaa (${draftEntry?['remarks'] ?? ''})')
                                              : 'Guji si aad tick u saarto (Joogay)',
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: isUserRole ? null : () => _onGridCellTap(s, d),
                                        child: _buildStatusBox(
                                          status,
                                          isSaving: isSaving,
                                          isDraft: isDraft,
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }),
                              // Joogay (Bishan) pill
                              SizedBox(
                                width: 105,
                                child: Center(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFDCFCE7),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      '$pCount casho',
                                      style: const TextStyle(
                                        color: Color(0xFF15803D),
                                        fontWeight: FontWeight.w700,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              // Maqnaa (Bishan) pill
                              SizedBox(
                                width: 105,
                                child: Center(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFEE2E2),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      '$aCount casho',
                                      style: const TextStyle(
                                        color: Color(0xFFDC2626),
                                        fontWeight: FontWeight.w700,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              // %
                              SizedBox(
                                width: 64,
                                child: Center(
                                  child: Text(
                                    '$pct%',
                                    style: const TextStyle(
                                      color: Color(0xFF0F172A),
                                      fontWeight: FontWeight.w800,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildStatusBox(String? status, {bool isSaving = false, bool isDraft = false}) {
    Color bg;
    Color border;
    Widget child;

    if (status == 'Present') {
      bg = const Color(0xFFDCFCE7);
      border = isDraft ? const Color(0xFF16A34A) : const Color(0xFF86EFAC);
      child = const Icon(Icons.check_rounded, size: 17, color: Color(0xFF16A34A));
    } else if (status == 'Absent') {
      bg = const Color(0xFFFEE2E2);
      border = isDraft ? const Color(0xFFDC2626) : const Color(0xFFFCA5A5);
      child = const Icon(Icons.close_rounded, size: 16, color: Color(0xFFDC2626));
    } else {
      bg = Colors.white;
      border = const Color(0xFFCBD5E1);
      child = const SizedBox.shrink();
    }

    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border, width: isDraft ? 1.8 : 1.2),
      ),
      child: isSaving
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : child,
    );
  }

  // Tab 2: Hubi Maalinta (Single-day inspection + remarks)
  Widget _buildDailyCheckView(bool isMobile) {
    final students = _filteredStudents;
    final ymd = _ymd(_selectedDate);
    int dayPresent = 0;
    int dayAbsent = 0;
    int dayUnmarked = 0;

    for (final s in students) {
      final st = _attendanceMap[_cellKey(s.name, s.className, ymd)]?['status'];
      if (st == 'Present') {
        dayPresent++;
      } else if (st == 'Absent') {
        dayAbsent++;
      } else {
        dayUnmarked++;
      }
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Hubinta Maalinta: ${_somaliWeekdayPill(_selectedDate)}',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Joogay: $dayPresent  •  Maqnaa: $dayAbsent  •  Dhawriman: $dayUnmarked',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                  ),
                ],
              ),
              if (!isUserRole)
                Wrap(
                  spacing: 8,
                  children: [
                    ElevatedButton.icon(
                      onPressed: _isBulkSaving
                          ? null
                          : () => _markAllForDay(_selectedDate, present: true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF16A34A),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                      ),
                      icon: const Icon(Icons.done_all, size: 16),
                      label: const Text('Dhammaan Joogay', style: TextStyle(fontSize: 12)),
                    ),
                    OutlinedButton.icon(
                      onPressed: _isBulkSaving
                          ? null
                          : () => _markAllForDay(_selectedDate, present: false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFDC2626),
                        side: const BorderSide(color: Color(0xFFFCA5A5)),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                      ),
                      icon: const Icon(Icons.close, size: 16),
                      label: const Text('Dhammaan Maqnaa', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
            ],
          ),
          const Divider(height: 24, color: Color(0xFFE2E8F0)),
          if (students.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(
                child: Text('Arday lama helin', style: TextStyle(color: Color(0xFF64748B))),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: students.length,
              separatorBuilder: (_, __) => const Divider(height: 1, color: Color(0xFFF1F5F9)),
              itemBuilder: (ctx, i) {
                final s = students[i];
                final key = _cellKey(s.name, s.className, ymd);
                final savedEntry = _attendanceMap[key];
                final draftEntry = _draftAttendance[key];
                final status = savedEntry?['status'] ?? draftEntry?['status'];
                final remarks = savedEntry?['remarks'] ?? draftEntry?['remarks'] ?? '';
                final isDraftAbsent = savedEntry == null && draftEntry?['status'] == 'Absent';

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.name,
                                  style: const TextStyle(
                                    color: Color(0xFF1E3A8A),
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
                                ),
                                Text(
                                  '${_studentCode(s)} • Fasalka ${s.className}'
                                  '${remarks.isNotEmpty ? " • Sabab: $remarks" : ""}',
                                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                                ),
                              ],
                            ),
                          ),
                          if (!isUserRole) ...[
                            if (savedEntry != null)
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => _showAlreadyMarkedNotice(s, _selectedDate),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: savedEntry['status'] == 'Present'
                                        ? const Color(0xFFDCFCE7)
                                        : const Color(0xFFFEE2E2),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: savedEntry['status'] == 'Present'
                                          ? const Color(0xFF86EFAC)
                                          : const Color(0xFFFCA5A5),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        savedEntry['status'] == 'Present'
                                            ? Icons.check_circle
                                            : Icons.cancel,
                                        size: 14,
                                        color: savedEntry['status'] == 'Present'
                                            ? const Color(0xFF16A34A)
                                            : const Color(0xFFDC2626),
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        savedEntry['status'] == 'Present'
                                            ? 'Joogay • Waa la xaadiriyey'
                                            : 'Maqnaa • Waa la xaadiriyey',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: savedEntry['status'] == 'Present'
                                              ? const Color(0xFF15803D)
                                              : const Color(0xFFDC2626),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  setState(() {
                                    if (draftEntry == null) {
                                      // Marka hore wax tik ah ma saarna -> guji si tick (Present) u saarto
                                      _draftAttendance[key] = {
                                        'status': 'Present',
                                        'remarks': '',
                                        'studentName': s.name,
                                        'className': s.className,
                                        'date': ymd,
                                      };
                                    } else if (draftEntry['status'] == 'Present') {
                                      // Marka tick-ga laga qaado -> sababta uu ku maqnaa ha soo baxdo
                                      _draftAttendance[key] = {
                                        'status': 'Absent',
                                        'remarks': '',
                                        'studentName': s.name,
                                        'className': s.className,
                                        'date': ymd,
                                      };
                                    } else {
                                      _draftAttendance.remove(key);
                                    }
                                  });
                                },
                                child: _buildStatusBox(status, isDraft: draftEntry != null),
                              ),
                          ] else
                            _buildStatusBox(status),
                        ],
                      ),
                      // Marka tick laga qaado -> Sababta uu ku maqnaa ayaa soo baxaysa!
                      if (isDraftAbsent && !isUserRole) ...[
                        const SizedBox(height: 8),
                        TextFormField(
                          initialValue: remarks,
                          onChanged: (v) {
                            _draftAttendance[key] = {
                              'status': 'Absent',
                              'remarks': v,
                              'studentName': s.name,
                              'className': s.className,
                              'date': ymd,
                            };
                          },
                          decoration: InputDecoration(
                            hintText: 'Sababta uu ku maqnaa...',
                            isDense: true,
                            filled: true,
                            fillColor: const Color(0xFFFEF2F2),
                            prefixIcon: const Icon(Icons.edit_note, size: 18, color: Color(0xFFDC2626)),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: const BorderSide(color: Color(0xFFFCA5A5)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: const BorderSide(color: Color(0xFFFCA5A5)),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _dayChoiceChip({
    required String label,
    required bool selected,
    required Color activeColor,
    required Color activeBg,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? activeBg : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? activeColor : const Color(0xFFE2E8F0)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: selected ? activeColor : const Color(0xFF64748B),
          ),
        ),
      ),
    );
  }

  Future<void> _promptReasonAndMarkAbsent(
    StudentModel s,
    DateTime day,
    String existingReason,
  ) async {
    final ctrl = TextEditingController(text: existingReason);
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text('Maqnaanshaha: ${s.name}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Sababta maqnaanshaha (ikhtiyaari)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Ka noqo')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626), foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Kaydi Maqan'),
          ),
        ],
      ),
    );
    if (reason != null) {
      await _setStudentStatusForDay(s, day, status: 'Absent', remarks: reason);
    }
  }

  // Tab 3: Warbixinta Bisha (Print)
  Widget _buildMonthlyReportView(bool isMobile) {
    final students = _filteredStudents;
    final monthName = DateFormat('MMMM yyyy').format(_selectedMonth);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Warbixinta Bisha: $monthName',
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  Text(
                    'Fasalka: ${_selectedClass ?? "Dhammaan Fasallada"}  •  Ardayda: ${students.length}',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                  ),
                ],
              ),
              ElevatedButton.icon(
                onPressed: _printAttendancePdf,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2563EB),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                label: const Text('Daabac Warbixinta Bisha (PDF)', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (students.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(
                child: Text('Arday lama helin', style: TextStyle(color: Color(0xFF64748B))),
              ),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowColor: WidgetStateProperty.all(const Color(0xFFF8FAFC)),
                columns: const [
                  DataColumn(label: Text('#', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Ardayga', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Fasalka', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Joogay (Bishan)', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Maqnaa (Bishan)', style: TextStyle(fontWeight: FontWeight.bold))),
                  DataColumn(label: Text('Heerka (%)', style: TextStyle(fontWeight: FontWeight.bold))),
                ],
                rows: List.generate(students.length, (i) {
                  final s = students[i];
                  final st = _studentMonthlyStats(s);
                  final p = st['present'] ?? 0;
                  final a = st['absent'] ?? 0;
                  final pct = (p + a) == 0 ? 0 : ((p / (p + a)) * 100).round();

                  return DataRow(
                    cells: [
                      DataCell(Text('${i + 1}')),
                      DataCell(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF1E3A8A))),
                            Text(_studentCode(s), style: const TextStyle(fontSize: 11, color: Color(0xFF64748B))),
                          ],
                        ),
                      ),
                      DataCell(Text(s.className)),
                      DataCell(
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: const Color(0xFFDCFCE7), borderRadius: BorderRadius.circular(8)),
                          child: Text('$p casho', style: const TextStyle(color: Color(0xFF15803D), fontWeight: FontWeight.w700, fontSize: 11.5)),
                        ),
                      ),
                      DataCell(
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: const Color(0xFFFEE2E2), borderRadius: BorderRadius.circular(8)),
                          child: Text('$a casho', style: const TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.w700, fontSize: 11.5)),
                        ),
                      ),
                      DataCell(Text('$pct%', style: const TextStyle(fontWeight: FontWeight.w800))),
                    ],
                  );
                }),
              ),
            ),
        ],
      ),
    );
  }
}
