import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:iftiinshe/Service/api_service.dart';
import 'models/student_model.dart';

class ExamReportPage extends StatefulWidget {
  final List<StudentModel> allStudents;
  final List<String> availableClasses;
  final List<String> subjects;
  final List<String> examTypes;
  final Map<String, int> examMaxMarks;
  final String? initialClass;

  const ExamReportPage({
    super.key,
    required this.allStudents,
    required this.availableClasses,
    required this.subjects,
    required this.examTypes,
    required this.examMaxMarks,
    this.initialClass,
  });

  @override
  State<ExamReportPage> createState() => _ExamReportPageState();
}

class _ExamReportPageState extends State<ExamReportPage> {
  String? selectedClass; // null = All Classes
  late String examType1;
  late String examType2;
  bool isLoading = true;
  bool isPrintMode = false;
  bool sortByTotalDesc = false;
  String searchQuery = '';
  Uint8List? _schoolLogoBytes;
  pw.MemoryImage? _cachedPdfLogo;
  String _principalName = '';
  String _headOfExamsName = '';
  String _schoolEmail = '';

  // studentId -> List<Map<String, dynamic>> of exam results
  final Map<int, List<Map<String, dynamic>>> _resultsByStudentId = {};
  // className.toLowerCase() -> (studentName.toLowerCase() -> absentDays)
  final Map<String, Map<String, int>> _absentCountsByClass = {};
  late List<StudentModel> _students;
  late List<String> _classes;
  late Map<String, int> _effectiveMaxMarks;

  @override
  void initState() {
    super.initState();
    _students = List<StudentModel>.from(widget.allStudents);
    _classes = List<String>.from(widget.availableClasses);
    _effectiveMaxMarks = Map<String, int>.from(widget.examMaxMarks);
    selectedClass = widget.initialClass ??
        (_classes.isNotEmpty ? _classes.first : null);
    examType1 = 'Term 1';
    examType2 = 'Term 2';
    _loadSchoolLogo();
    _fetchAllScopeResults();
  }

  Future<void> _loadSchoolLogo() async {
    try {
      final localMaxRaw = ApiService.readStorage('exam_max_marks_config');
      if (localMaxRaw != null && localMaxRaw.isNotEmpty) {
        final decoded = jsonDecode(localMaxRaw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final v = int.tryParse(entry.value.toString());
            if (v != null && v > 0) _effectiveMaxMarks[entry.key.toString()] = v;
          }
        }
      }
      final saved = await ApiService.getPersistentSetting('school_logo_base64');
      final savedPrincipal = await ApiService.getPersistentSetting('school_principal_name');
      final savedHeadExams = await ApiService.getPersistentSetting('school_head_of_exams_name');
      final savedEmail = await ApiService.getPersistentSetting('school_report_email');
      final savedMaxMarks = await ApiService.getPersistentSetting('exam_max_marks_config');
      if (mounted) {
        setState(() {
          if (saved != null && saved.isNotEmpty) {
            _schoolLogoBytes = base64Decode(saved);
            _cachedPdfLogo = pw.MemoryImage(_schoolLogoBytes!);
          }
          if (savedPrincipal != null) _principalName = savedPrincipal;
          if (savedHeadExams != null) _headOfExamsName = savedHeadExams;
          if (savedEmail != null) _schoolEmail = savedEmail;
          if (savedMaxMarks != null && savedMaxMarks.isNotEmpty) {
            try {
              final decoded = jsonDecode(savedMaxMarks);
              if (decoded is Map) {
                for (final entry in decoded.entries) {
                  final v = int.tryParse(entry.value.toString());
                  if (v != null && v > 0) _effectiveMaxMarks[entry.key.toString()] = v;
                }
              }
            } catch (_) {}
          }
        });
      }
    } catch (_) {}
  }

  String _gradeWord(String className) {
    final trimmed = className.trim().toUpperCase();
    final match = RegExp(r'^(\d+)').firstMatch(trimmed);
    if (match != null) {
      final num = int.tryParse(match.group(1)!);
      const words = {
        1: 'First Grade',
        2: 'Second Grade',
        3: 'Third Grade',
        4: 'Fourth Grade',
        5: 'Fifth Grade',
        6: 'Sixth Grade',
        7: 'Seventh Grade',
        8: 'Eighth Grade',
        9: 'Ninth Grade',
        10: 'Tenth Grade',
        11: 'Eleventh Grade',
        12: 'Twelfth Grade',
      };
      if (num != null && words.containsKey(num)) {
        return words[num]!;
      }
    }
    return className;
  }

  Future<void> _pickSchoolLogo({VoidCallback? onUpdated}) async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.image,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return;
      await ApiService.savePersistentSetting('school_logo_base64', base64Encode(bytes));
      if (mounted) {
        setState(() {
          _schoolLogoBytes = bytes;
          _cachedPdfLogo = pw.MemoryImage(bytes);
        });
        onUpdated?.call();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Logo-da iskuulka si guul leh ayaa loo kaydiyey!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Khalad soo galinta Logo-da: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  List<StudentModel> get _scopedStudents {
    var list = _students.where((s) {
      if (selectedClass == null) return true;
      return s.className.trim().toLowerCase() == selectedClass!.trim().toLowerCase();
    }).toList();

    if (searchQuery.trim().isNotEmpty) {
      final q = searchQuery.trim().toLowerCase();
      list = list.where((s) => s.name.toLowerCase().contains(q)).toList();
    }

    if (sortByTotalDesc) {
      list.sort((a, b) => _studentGrandTotal(b).compareTo(_studentGrandTotal(a)));
    } else {
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    return list;
  }

  List<String> get _scopedClasses {
    if (selectedClass != null) return [selectedClass!];
    return _classes;
  }

  Future<void> _fetchAllScopeResults() async {
    setState(() => isLoading = true);

    try {
      final freshStudents = await ApiService.getAllStudents(limit: 1000);
      if (freshStudents.isNotEmpty) {
        _students = freshStudents;
        final existingLower = _classes.map((c) => c.trim().toLowerCase()).toSet();
        for (final s in freshStudents) {
          final c = s.className.trim();
          if (c.isNotEmpty && !existingLower.contains(c.toLowerCase())) {
            _classes.add(c);
            existingLower.add(c.toLowerCase());
          }
        }
      }
    } catch (_) {}

    final targetStudents = selectedClass == null
        ? _students
        : _students
            .where((s) => s.className.trim().toLowerCase() == selectedClass!.trim().toLowerCase())
            .toList();

    final allResults = await ApiService.getAllExamResults();
    if (allResults != null) {
      final grouped = <int, List<Map<String, dynamic>>>{};
      for (final r in allResults) {
        final rawId = r['student_id'];
        final sid = rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '') ?? 0;
        if (sid > 0) {
          grouped.putIfAbsent(sid, () => <Map<String, dynamic>>[]).add(r);
        }
      }
      _resultsByStudentId
        ..clear()
        ..addAll(grouped);
      for (final s in targetStudents) {
        final id = s.id ?? int.tryParse(s.idString) ?? 0;
        if (id > 0) {
          _resultsByStudentId.putIfAbsent(id, () => <Map<String, dynamic>>[]);
        }
      }
    } else {
      // Fallback: fetch only students not yet loaded in small batches
      final toFetch = targetStudents.where((s) {
        final id = s.id ?? int.tryParse(s.idString) ?? 0;
        return id > 0 && !_resultsByStudentId.containsKey(id);
      }).toList();

      const int batchSize = 6;
      for (int i = 0; i < toFetch.length; i += batchSize) {
        final chunk = toFetch.sublist(i, (i + batchSize).clamp(0, toFetch.length));
        await Future.wait(chunk.map((s) async {
          final id = s.id ?? int.tryParse(s.idString) ?? 0;
          if (id > 0) {
            final res = await ApiService.getStudentResults(id);
            _resultsByStudentId[id] = res;
          }
        }));
      }
    }

    if (mounted) {
      setState(() => isLoading = false);
    }

    // Pre-fetch absent counts in background so clicking any student is 100% instant
    final scopeClassNames = _scopedClasses;
    for (final cls in scopeClassNames) {
      final clsKey = cls.trim().toLowerCase();
      if (!_absentCountsByClass.containsKey(clsKey)) {
        ApiService.getClassAbsentCounts(cls).then((counts) {
          _absentCountsByClass[clsKey] = counts;
        });
      }
    }
  }

  List<String> get _reportExamTypes {
    final list = <String>[
      'Term 1',
      'Term 2',
      'Final (Term 1 + Term 2)',
      'Monthly Exam',
      'Term 1 (Gaar)',
      'Pre-Final',
      'Final Exam',
    ];
    for (final t in widget.examTypes) {
      if (!list.contains(t)) list.add(t);
    }
    return list;
  }

  int _examMaxMark(String examType) {
    final norm = examType.trim().toLowerCase();
    if (norm == 'final (term 1 + term 2)') {
      return _examMaxMark('Term 1') + _examMaxMark('Term 2');
    }
    if (norm == 'term 1') {
      return (_effectiveMaxMarks['Monthly Exam'] ?? 10) +
          (_effectiveMaxMarks['Term 1'] ?? 40);
    }
    if (norm == 'term 2') {
      return (_effectiveMaxMarks['Pre-Final'] ??
              _effectiveMaxMarks['Pre-Monthly'] ??
              20) +
          (_effectiveMaxMarks['Final Exam'] ??
              _effectiveMaxMarks['Term 2'] ??
              30);
    }
    if (norm == 'term 1 (gaar)') {
      return _effectiveMaxMarks['Term 1'] ?? 40;
    }
    return _effectiveMaxMarks[examType] ?? 100;
  }

  num? _rawScore(StudentModel s, String examType, String subject) {
    final id = s.id ?? int.tryParse(s.idString) ?? 0;
    final results = _resultsByStudentId[id];
    if (results == null) return null;
    final targetExam = examType.trim().toLowerCase();
    final targetSubj = subject.trim().toLowerCase();
    for (final r in results) {
      if ((r['exam_type']?.toString().trim().toLowerCase() ?? '') == targetExam &&
          (r['subject']?.toString().trim().toLowerCase() ?? '') == targetSubj) {
        final val = r['score'];
        if (val == null) return null;
        return (val is num) ? val : num.tryParse(val.toString());
      }
    }
    return null;
  }

  num? _getScore(StudentModel s, String examType, String subject) {
    final norm = examType.trim().toLowerCase();
    if (norm == 'final (term 1 + term 2)') {
      final t1 = _getScore(s, 'Term 1', subject);
      final t2 = _getScore(s, 'Term 2', subject);
      if (t1 == null && t2 == null) return null;
      return (t1 ?? 0) + (t2 ?? 0);
    }
    if (norm == 'term 1') {
      final m1 = _rawScore(s, 'Monthly Exam', subject);
      final t1 = _rawScore(s, 'Term 1', subject);
      if (m1 == null && t1 == null) return null;
      return (m1 ?? 0) + (t1 ?? 0);
    }
    if (norm == 'term 2') {
      final pf = _rawScore(s, 'Pre-Final', subject);
      final pm = _rawScore(s, 'Pre-Monthly', subject);
      final fn = _rawScore(s, 'Final Exam', subject);
      final t2 = _rawScore(s, 'Term 2', subject);
      if (pf == null && pm == null && fn == null && t2 == null) return null;
      return (pf ?? 0) + (pm ?? 0) + (fn ?? 0) + (t2 ?? 0);
    }
    if (norm == 'term 1 (gaar)') {
      return _rawScore(s, 'Term 1', subject);
    }
    return _rawScore(s, examType, subject);
  }

  num _getExamTotal(StudentModel s, String examType) {
    num total = 0;
    for (final subj in widget.subjects) {
      final sc = _getScore(s, examType, subj);
      if (sc != null) total += sc;
    }
    return total;
  }

  num _studentGrandTotal(StudentModel s) {
    if (examType1 == examType2) return _getExamTotal(s, examType1);
    return _getExamTotal(s, examType1) + _getExamTotal(s, examType2);
  }

  int _countMarksEntered(List<StudentModel> students, String examType) {
    int count = 0;
    for (final s in students) {
      for (final subj in widget.subjects) {
        if (_getScore(s, examType, subj) != null) {
          count++;
        }
      }
    }
    return count;
  }

  String _formatNum(num? val) {
    if (val == null) return '-';
    return (val % 1 == 0) ? val.toInt().toString() : val.toStringAsFixed(1);
  }

  String _shortSubject(String s) {
    switch (s.toLowerCase()) {
      case 'islamic':
        return 'Islamic';
      case 'arabic':
        return 'Arabic';
      case 'somali':
        return 'Somali';
      case 'english':
        return 'English';
      case 'math':
        return 'Maths';
      case 'science':
        return 'Science';
      case 'social':
        return 'Social';
      default:
        return s.length > 8 ? '${s.substring(0, 7)}.' : s;
    }
  }

  String _shortExamLabel(String examType) {
    if (examType == 'Final (Term 1 + Term 2)') return 'FT';
    if (examType == 'Monthly Exam') return 'M1';
    if (examType == 'Term 1') return 'T1';
    if (examType == 'Term 1 (Gaar)') return 'T1E';
    if (examType == 'Term 2') return 'T2';
    if (examType == 'Pre-Monthly') return 'PM';
    if (examType == 'Pre-Final') return 'PF';
    if (examType == 'Final Exam') return 'FN';
    return 'E1';
  }

  @override
  Widget build(BuildContext context) {
    final students = _scopedStudents;
    final classes = _scopedClasses;
    final totalExpected = students.length * widget.subjects.length;
    final entered1 = _countMarksEntered(students, examType1);
    final entered2 = _countMarksEntered(students, examType2);
    final generatedStr = DateFormat('M/d/yyyy h:mm a').format(DateTime.now());
    final schoolName = (ApiService.currentTenantName != null && ApiService.currentTenantName!.isNotEmpty)
        ? ApiService.currentTenantName!
        : 'Iftiinshe School';

    return Scaffold(
      backgroundColor: const Color(0xFFE2E8F0),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Primary Exam Report',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        actions: [
          IconButton(
            tooltip: isPrintMode ? 'Muuji Shaandhaynta (Show Filters)' : 'Qari Shaandhaynta (Print View)',
            onPressed: () => setState(() => isPrintMode = !isPrintMode),
            icon: Icon(isPrintMode ? Icons.filter_list : Icons.visibility_off_outlined),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: ElevatedButton.icon(
              onPressed: isLoading
                  ? null
                  : () {
                      setState(() => isPrintMode = true);
                      _printReportPdf(schoolName, students, classes, generatedStr);
                    },
              icon: const Icon(Icons.print, size: 18),
              label: const Text('Print / PDF (A4 Landscape)'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0D9488),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Filter Bar (hidden when printing / Print View)
          if (!isPrintMode)
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // Class Filter
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Fasalka: ', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF1E3A8A))),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: DropdownButton<String?>(
                        value: selectedClass,
                        underline: const SizedBox(),
                        items: [
                          const DropdownMenuItem<String?>(value: null, child: Text('All Classes')),
                          ..._classes.map((c) => DropdownMenuItem<String?>(value: c, child: Text(c))),
                        ],
                        onChanged: (val) {
                          setState(() => selectedClass = val);
                          _fetchAllScopeResults();
                        },
                      ),
                    ),
                  ],
                ),
                // Exam 1 Selector
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Exam 1: ', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF1D4ED8))),
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.blue.shade200),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: DropdownButton<String>(
                        value: examType1,
                        underline: const SizedBox(),
                        items: _reportExamTypes.map((e) => DropdownMenuItem(value: e, child: Text(e))).toList(),
                        onChanged: (val) => setState(() => examType1 = val!),
                      ),
                    ),
                  ],
                ),
                // Exam 2 Selector
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Exam 2: ', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF0F766E))),
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.teal.shade200),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: DropdownButton<String>(
                        value: examType2,
                        underline: const SizedBox(),
                        items: _reportExamTypes.map((e) => DropdownMenuItem(value: e, child: Text(e))).toList(),
                        onChanged: (val) => setState(() => examType2 = val!),
                      ),
                    ),
                  ],
                ),
                // Search
                SizedBox(
                  width: 210,
                  height: 38,
                  child: TextField(
                    onChanged: (v) => setState(() => searchQuery = v),
                    decoration: InputDecoration(
                      hintText: 'Raadi arday...',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ),
                // Sort toggle
                ActionChip(
                  avatar: Icon(sortByTotalDesc ? Icons.arrow_downward : Icons.sort_by_alpha, size: 16),
                  label: Text(sortByTotalDesc ? 'Top Marks' : 'A-Z'),
                  onPressed: () => setState(() => sortByTotalDesc = !sortByTotalDesc),
                ),
                // Dedicated Academic Performance button right beside A-Z
                ElevatedButton.icon(
                  onPressed: isLoading ? null : () => _showAcademicPerformanceDialog(students),
                  icon: const Icon(Icons.analytics_rounded, size: 16),
                  label: const Text('Academic Performance', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF4338CA),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    elevation: 1,
                  ),
                ),
                // Upload School Logo button before printing student reports
                OutlinedButton.icon(
                  onPressed: () => _pickSchoolLogo(),
                  icon: Icon(_schoolLogoBytes != null ? Icons.check_circle : Icons.add_photo_alternate_outlined, size: 16, color: const Color(0xFF0F766E)),
                  label: Text(
                    _schoolLogoBytes != null ? 'Logo ✓' : 'Upload Logo',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF0F766E)),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFF0F766E)),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: isLoading
                ? const Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CircularProgressIndicator(color: Color(0xFF0F766E)),
                        SizedBox(height: 12),
                        Text('Waxaa la soo ururinayaa natiijooyinka ardayda...', style: TextStyle(fontWeight: FontWeight.w600)),
                      ],
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(18),
                    child: Center(
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 1320),
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          boxShadow: [
                            BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 18, offset: const Offset(0, 6)),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 1. NAVY-TO-TEAL GRADIENT BANNER
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [Color(0xFF0C3B6E), Color(0xFF0F766E)],
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                ),
                                borderRadius: BorderRadius.all(Radius.circular(4)),
                              ),
                              child: Column(
                                children: [
                                  const Text(
                                    'NATIONAL EDUCATION SYSTEM — PRIMARY EXAMINATION REPORT (LANDSCAPE A4)',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: Colors.white70,
                                      fontSize: 10,
                                      letterSpacing: 1.4,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    schoolName,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 24,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  const Text(
                                    'Region: Maroodijeex  |  District: Hargaysa  |  Level: Primary',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Colors.white, fontSize: 12),
                                  ),
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    alignment: WrapAlignment.center,
                                    children: [
                                      _bannerPill('Academic year: ${DateTime.now().year}/${DateTime.now().year + 1}'),
                                      _bannerPill('$examType1 + $examType2'),
                                      _bannerPill('Scope: ${selectedClass ?? "All Classes"}'),
                                      _bannerPill(
                                        _examMaxMark(examType1) == _examMaxMark(examType2)
                                            ? 'Max mark: ${_examMaxMark(examType1)}'
                                            : 'Max mark: ${_examMaxMark(examType1)} / ${_examMaxMark(examType2)}',
                                      ),
                                      _bannerPill('Type: Marks entered'),
                                      _bannerPill('Prepared by: Exam Office'),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),

                            // 2. FIVE KPI SUMMARY CARDS
                            LayoutBuilder(
                              builder: (ctx, constraints) {
                                final isNarrow = constraints.maxWidth < 750;
                                final cards = [
                                  _kpiCard('TOTAL STUDENTS', '${students.length}'),
                                  _kpiCard('CLASSES', '${classes.length}'),
                                  _kpiCard('${examType1.toUpperCase()} MARKS', '$entered1 / $totalExpected'),
                                  _kpiCard('${examType2.toUpperCase()} MARKS', '$entered2 / $totalExpected'),
                                  _kpiCard('GENERATED', generatedStr, smallValue: true),
                                ];
                                if (isNarrow) {
                                  return Wrap(
                                    spacing: 10,
                                    runSpacing: 10,
                                    children: cards.map((c) => SizedBox(width: (constraints.maxWidth - 10) / 2, child: c)).toList(),
                                  );
                                }
                                return Row(
                                  children: cards
                                      .map((c) => Expanded(
                                            child: Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 5),
                                              child: c,
                                            ),
                                          ))
                                      .toList(),
                                );
                              },
                            ),
                            const SizedBox(height: 18),

                            // 3. CLASS REPORT TABLES
                            ...classes.map((cls) {
                              final clsStudents = students
                                  .where((s) => s.className.trim().toLowerCase() == cls.trim().toLowerCase())
                                  .toList();
                              if (clsStudents.isEmpty) return const SizedBox.shrink();
                              return _buildClassSection(cls, clsStudents, schoolName);
                            }),

                            const SizedBox(height: 24),

                            // 4. SIGNATURE FOOTER (SCREENSHOT 2)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                              decoration: BoxDecoration(
                                border: Border.all(color: const Color(0xFFCBD5E1)),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Column(
                                children: [
                                  Row(
                                    children: [
                                      _signatureSlot('HEAD TEACHER SIGNATURE'),
                                      const SizedBox(width: 28),
                                      _signatureSlot('EXAM OFFICER SIGNATURE'),
                                      const SizedBox(width: 28),
                                      _signatureSlot('DATE'),
                                    ],
                                  ),
                                  const SizedBox(height: 18),
                                  const Text(
                                    'Confidential — for official school use only. National Education System.',
                                    style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _bannerPill(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.16),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withOpacity(0.35)),
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500),
      ),
    );
  }

  Widget _kpiCard(String label, String value, {bool smallValue = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 6, offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        children: [
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFF64748B),
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: const Color(0xFF0F172A),
              fontSize: smallValue ? 13 : 18,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  ({num obtained, int entries}) _computeExamScopeStats(
    List<StudentModel> students,
    List<String> examKeys,
  ) {
    num obtained = 0;
    int entries = 0;
    for (final s in students) {
      final id = s.id ?? int.tryParse(s.idString) ?? 0;
      final results = _resultsByStudentId[id];
      if (results == null) continue;
      for (final subj in widget.subjects) {
        for (final r in results) {
          final rType = (r['exam_type']?.toString() ?? '').trim().toLowerCase();
          final rSubj = (r['subject']?.toString() ?? '').trim().toLowerCase();
          if (rSubj == subj.trim().toLowerCase() &&
              examKeys.any((k) => k.toLowerCase() == rType)) {
            final val = r['score'];
            if (val != null) {
              final parsed = (val is num) ? val : num.tryParse(val.toString());
              if (parsed != null) {
                obtained += parsed;
                entries++;
              }
            }
            break;
          }
        }
      }
    }
    return (obtained: obtained, entries: entries);
  }

  Widget _buildAcademicPerformanceOverview(List<StudentModel> students) {
    final int subjectCount = widget.subjects.length;
    final int studentCount = students.length;

    final examSpecs = [
      (
        title: 'Monthly Exam',
        weight: 10,
        keys: ['Monthly Exam'],
        color: const Color(0xFF1D4ED8),
        bg: const Color(0xFFEFF6FF),
        icon: Icons.calendar_today_rounded,
      ),
      (
        title: 'Term 1',
        weight: 40,
        keys: ['Term 1'],
        color: const Color(0xFF0F766E),
        bg: const Color(0xFFF0FDFA),
        icon: Icons.menu_book_rounded,
      ),
      (
        title: 'Pre-Monthly',
        weight: 10,
        keys: ['Pre-Monthly', 'Pre-Final'],
        color: const Color(0xFFD97706),
        bg: const Color(0xFFFFFBEB),
        icon: Icons.speed_rounded,
      ),
      (
        title: 'Final Exam',
        weight: 40,
        keys: ['Final Exam'],
        color: const Color(0xFF7E22CE),
        bg: const Color(0xFFFAF5FF),
        icon: Icons.emoji_events_rounded,
      ),
    ];

    num overallObtained = 0;
    bool anyExamCompleted = false;
    final int overallMaxPerStudent = subjectCount * 100;
    final int overallMaxScope = (studentCount > 0 ? studentCount : 1) * overallMaxPerStudent;

    final List<Widget> examCards = [];
    for (final spec in examSpecs) {
      final stats = _computeExamScopeStats(students, spec.keys);
      final int maxPerStudent = subjectCount * spec.weight;
      final int maxScope = (studentCount > 0 ? studentCount : 1) * maxPerStudent;
      final bool isCompleted = stats.entries > 0;
      if (isCompleted) {
        anyExamCompleted = true;
        overallObtained += stats.obtained;
      }

      examCards.add(
        _performanceExamCard(
          title: spec.title,
          weightPercent: spec.weight,
          maxPerStudent: maxPerStudent,
          maxScope: maxScope,
          obtained: stats.obtained,
          studentCount: studentCount,
          isCompleted: isCompleted,
          color: spec.color,
          bg: spec.bg,
          icon: spec.icon,
        ),
      );
    }

    final double overallRatio = (anyExamCompleted && overallMaxScope > 0)
        ? (overallObtained / overallMaxScope).clamp(0.0, 1.0)
        : 0.0;
    final double overallPct = overallRatio * 100;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Section Header
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E3A8A).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.analytics_rounded, color: Color(0xFF1E3A8A), size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Academic Performance Overview',
                      style: TextStyle(
                        color: Color(0xFF0F172A),
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'Active Subjects: $subjectCount  •  Scope: ${selectedClass ?? "All Classes"} ($studentCount student${studentCount == 1 ? "" : "s"})',
                      style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Four Responsive Performance Cards
          LayoutBuilder(
            builder: (ctx, constraints) {
              if (constraints.maxWidth >= 900) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: examCards
                      .map((c) => Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 5),
                              child: c,
                            ),
                          ))
                      .toList(),
                );
              }
              final double cardW = constraints.maxWidth >= 560
                  ? (constraints.maxWidth - 12) / 2
                  : constraints.maxWidth;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: examCards.map((c) => SizedBox(width: cardW, child: c)).toList(),
              );
            },
          ),
          const SizedBox(height: 14),

          // OVERALL TOTAL SECTION
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF0F172A), Color(0xFF1E3A8A)],
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.summarize_rounded, color: Colors.white, size: 22),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'OVERALL TOTAL (100%)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.6,
                              ),
                            ),
                            Text(
                              'Max per student: $overallMaxPerStudent ($subjectCount subjects × 100)',
                              style: const TextStyle(color: Colors.white70, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        _overallStatPill(
                          'OBTAINED MARKS',
                          anyExamCompleted ? _formatNum(overallObtained) : 'PENDING',
                          highlight: anyExamCompleted ? const Color(0xFF34D399) : Colors.amber.shade300,
                        ),
                        _overallStatPill(
                          'MAX POSSIBLE MARKS',
                          '$overallMaxScope',
                          highlight: Colors.white,
                        ),
                        _overallStatPill(
                          'PERCENTAGE',
                          anyExamCompleted ? '${overallPct.toStringAsFixed(1)}%' : 'PENDING',
                          highlight: anyExamCompleted ? const Color(0xFF38BDF8) : Colors.amber.shade300,
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: overallRatio,
                    minHeight: 8,
                    backgroundColor: Colors.white.withOpacity(0.18),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      anyExamCompleted ? const Color(0xFF34D399) : Colors.amber.shade300,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _overallStatPill(String label, String value, {required Color highlight}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withOpacity(0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 9.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(value, style: TextStyle(color: highlight, fontSize: 14, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _performanceExamCard({
    required String title,
    required int weightPercent,
    required int maxPerStudent,
    required int maxScope,
    required num obtained,
    required int studentCount,
    required bool isCompleted,
    required Color color,
    required Color bg,
    required IconData icon,
  }) {
    final double ratio = (isCompleted && maxScope > 0) ? (obtained / maxScope).clamp(0.0, 1.0) : 0.0;
    final double pct = ratio * 100;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.25)),
        boxShadow: [
          BoxShadow(color: color.withOpacity(0.06), blurRadius: 8, offset: const Offset(0, 3)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
                child: Icon(icon, color: color, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 13.5),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$weightPercent%',
                  style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 11),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('OBTAINED', style: TextStyle(color: Color(0xFF64748B), fontSize: 9.5, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 2),
                  isCompleted
                      ? Text(
                          _formatNum(obtained),
                          style: const TextStyle(color: Color(0xFF0F172A), fontSize: 17, fontWeight: FontWeight.bold),
                        )
                      : Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.amber.shade50,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.amber.shade300),
                          ),
                          child: Text(
                            'PENDING',
                            style: TextStyle(color: Colors.amber.shade900, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Text('MAX MARKS', style: TextStyle(color: Color(0xFF64748B), fontSize: 9.5, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 2),
                  Text(
                    '$maxScope',
                    style: const TextStyle(color: Color(0xFF334155), fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Per student max: $maxPerStudent (${widget.subjects.length} × $weightPercent)',
            style: const TextStyle(color: Color(0xFF64748B), fontSize: 10.5),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 6,
                    backgroundColor: const Color(0xFFE2E8F0),
                    valueColor: AlwaysStoppedAnimation<Color>(isCompleted ? color : Colors.amber.shade400),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                isCompleted ? '${pct.toStringAsFixed(1)}%' : 'PENDING',
                style: TextStyle(
                  color: isCompleted ? color : Colors.amber.shade900,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _signatureSlot(String title) {
    return Expanded(
      child: Column(
        children: [
          const SizedBox(height: 22),
          Container(height: 1.5, color: const Color(0xFF0F172A)),
          const SizedBox(height: 8),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Color(0xFF475569),
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClassSection(String className, List<StudentModel> clsStudents, String schoolName) {
    final t1Short = _shortExamLabel(examType1);
    final t2Short = _shortExamLabel(examType2);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Class: $className',
                style: const TextStyle(
                  color: Color(0xFF1E3A8A),
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFA7F3D0)),
                ),
                child: Text(
                  '${clsStudents.length} student(s)',
                  style: const TextStyle(
                    color: Color(0xFF065F46),
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFCBD5E1)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // TIER 1 HEADER (Group Headers)
                Row(
                  children: [
                    _headerCell('#', width: 34, bg: const Color(0xFF1E3A8A)),
                    _headerCell('Student ID', width: 76, bg: const Color(0xFF1E3A8A)),
                    _headerCell('Student name', width: 210, bg: const Color(0xFF1E3A8A), align: Alignment.centerLeft),
                    // Exam 1 Group
                    Container(
                      width: widget.subjects.length * 46.0,
                      height: 28,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        color: Color(0xFF1D4ED8),
                        border: Border(
                          left: BorderSide(color: Colors.white24),
                          bottom: BorderSide(color: Colors.white24),
                        ),
                      ),
                      child: Text(
                        examType1,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11),
                      ),
                    ),
                    _headerCell('$t1Short Total', width: 56, bg: const Color(0xFF1E40AF)),
                    // Exam 2 Group
                    Container(
                      width: widget.subjects.length * 46.0,
                      height: 28,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        color: Color(0xFF0F766E),
                        border: Border(
                          left: BorderSide(color: Colors.white24),
                          bottom: BorderSide(color: Colors.white24),
                        ),
                      ),
                      child: Text(
                        examType2,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11),
                      ),
                    ),
                    _headerCell('$t2Short Total', width: 56, bg: const Color(0xFF115E59)),
                    _headerCell('Final Total', width: 64, bg: const Color(0xFF6B21A8)),
                  ],
                ),
                // TIER 2 HEADER (Subject Columns)
                Row(
                  children: [
                    _subHeaderCell('', width: 34, bg: const Color(0xFF1E3A8A)),
                    _subHeaderCell('', width: 76, bg: const Color(0xFF1E3A8A)),
                    _subHeaderCell('', width: 210, bg: const Color(0xFF1E3A8A)),
                    ...widget.subjects.map((s) => _subHeaderCell(_shortSubject(s), width: 46, bg: const Color(0xFF1D4ED8))),
                    _subHeaderCell('', width: 56, bg: const Color(0xFF1E40AF)),
                    ...widget.subjects.map((s) => _subHeaderCell(_shortSubject(s), width: 46, bg: const Color(0xFF0F766E))),
                    _subHeaderCell('', width: 56, bg: const Color(0xFF115E59)),
                    _subHeaderCell('', width: 64, bg: const Color(0xFF6B21A8)),
                  ],
                ),
                // DATA ROWS
                ...List.generate(clsStudents.length, (idx) {
                  final s = clsStudents[idx];
                  final rowBg = idx.isEven ? Colors.white : const Color(0xFFF8FAFC);
                  final sId = s.id?.toString() ?? s.idString;
                  final t1Total = _getExamTotal(s, examType1);
                  final t2Total = _getExamTotal(s, examType2);
                  final grandTotal = _studentGrandTotal(s);

                  return InkWell(
                    onTap: () => _showIndividualStudentReportDialog(s, clsStudents, schoolName),
                    child: Row(
                      children: [
                        _dataCell('${idx + 1}', width: 34, bg: rowBg),
                        _dataCell(sId, width: 76, bg: rowBg),
                        Container(
                          width: 210,
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          alignment: Alignment.centerLeft,
                          decoration: BoxDecoration(
                            color: rowBg,
                            border: const Border(
                              top: BorderSide(color: Color(0xFFE2E8F0)),
                              left: BorderSide(color: Color(0xFFE2E8F0)),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  s.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF1E3A8A),
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              if (!isPrintMode)
                                const Icon(Icons.print_outlined, size: 13, color: Color(0xFF0F766E)),
                            ],
                          ),
                        ),
                        ...widget.subjects.map((subj) {
                          final sc = _getScore(s, examType1, subj);
                          return _dataCell(_formatNum(sc), width: 46, bg: rowBg);
                        }),
                        _dataCell(
                          _formatNum(t1Total),
                          width: 56,
                          bg: rowBg,
                          bold: true,
                          color: const Color(0xFF1E40AF),
                        ),
                        ...widget.subjects.map((subj) {
                          final sc = _getScore(s, examType2, subj);
                          return _dataCell(_formatNum(sc), width: 46, bg: rowBg);
                        }),
                        _dataCell(
                          _formatNum(t2Total),
                          width: 56,
                          bg: rowBg,
                          bold: true,
                          color: const Color(0xFF0F766E),
                        ),
                        _dataCell(
                          _formatNum(grandTotal),
                          width: 64,
                          bg: rowBg,
                          bold: true,
                          color: const Color(0xFF991B1B),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _headerCell(String text, {required double width, required Color bg, Alignment align = Alignment.center}) {
    return Container(
      width: width,
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: align,
      decoration: BoxDecoration(
        color: bg,
        border: const Border(left: BorderSide(color: Colors.white24)),
      ),
      child: Text(
        text,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 10.5),
      ),
    );
  }

  Widget _subHeaderCell(String text, {required double width, required Color bg}) {
    return Container(
      width: width,
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        border: const Border(
          left: BorderSide(color: Colors.white24),
          bottom: BorderSide(color: Colors.white24),
        ),
      ),
      child: Text(
        text,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 9.5),
      ),
    );
  }

  Widget _dataCell(
    String text, {
    required double width,
    required Color bg,
    Alignment align = Alignment.center,
    bool bold = false,
    Color color = const Color(0xFF1E293B),
  }) {
    return Container(
      width: width,
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: align,
      decoration: BoxDecoration(
        color: bg,
        border: const Border(
          top: BorderSide(color: Color(0xFFE2E8F0)),
          left: BorderSide(color: Color(0xFFE2E8F0)),
        ),
      ),
      child: Text(
        text,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );
  }

  Future<void> _printReportPdf(
    String schoolName,
    List<StudentModel> students,
    List<String> classes,
    String generatedStr,
  ) async {
    final pdf = pw.Document();
    final totalExpected = students.length * widget.subjects.length;
    final entered1 = _countMarksEntered(students, examType1);
    final entered2 = _countMarksEntered(students, examType2);
    final t1Short = _shortExamLabel(examType1);
    final t2Short = _shortExamLabel(examType2);

    final navy = PdfColor.fromHex('#1E3A8A');
    final navyDark = PdfColor.fromHex('#1E40AF');
    final blue = PdfColor.fromHex('#1D4ED8');
    final teal = PdfColor.fromHex('#0F766E');
    final tealDark = PdfColor.fromHex('#115E59');
    final purple = PdfColor.fromHex('#6B21A8');
    final crimson = PdfColor.fromHex('#991B1B');
    final borderGrey = PdfColor.fromHex('#CBD5E1');
    final rowAlt = PdfColor.fromHex('#F8FAFC');
    final greenBg = PdfColor.fromHex('#ECFDF5');
    final greenBorder = PdfColor.fromHex('#A7F3D0');
    final greenText = PdfColor.fromHex('#065F46');

    const double usableWidth = 805.89; // A4 landscape (841.89) - 2*18 margin
    const double colNumW = 22;
    const double colIdW = 46;
    const double colNameW = 130;
    const double colTot1W = 36;
    const double colTot2W = 36;
    const double colFinalW = 40;
    final int subjCount = widget.subjects.isNotEmpty ? widget.subjects.length : 1;
    final double subjW = (usableWidth - colNumW - colIdW - colNameW - colTot1W - colTot2W - colFinalW) / (subjCount * 2);

    final Map<int, pw.TableColumnWidth> pdfColWidths = {
      0: const pw.FixedColumnWidth(colNumW),
      1: const pw.FixedColumnWidth(colIdW),
      2: const pw.FixedColumnWidth(colNameW),
      for (int j = 0; j < subjCount; j++) 3 + j: pw.FixedColumnWidth(subjW),
      3 + subjCount: const pw.FixedColumnWidth(colTot1W),
      for (int j = 0; j < subjCount; j++) 4 + subjCount + j: pw.FixedColumnWidth(subjW),
      4 + subjCount * 2: const pw.FixedColumnWidth(colTot2W),
      5 + subjCount * 2: const pw.FixedColumnWidth(colFinalW),
    };

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(18),
        build: (context) => [
          // Banner
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: pw.BoxDecoration(
              gradient: pw.LinearGradient(colors: [PdfColor.fromHex('#0C3B6E'), teal]),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text(
                  'NATIONAL EDUCATION SYSTEM — PRIMARY EXAMINATION REPORT (LANDSCAPE A4)',
                  style: const pw.TextStyle(color: PdfColors.white, fontSize: 8),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  schoolName,
                  style: pw.TextStyle(color: PdfColors.white, fontSize: 18, fontWeight: pw.FontWeight.bold),
                ),
                pw.SizedBox(height: 2),
                pw.Text(
                  'Region: Maroodijeex  |  District: Hargaysa  |  Level: Primary',
                  style: const pw.TextStyle(color: PdfColors.white, fontSize: 9),
                ),
                pw.SizedBox(height: 8),
                pw.Wrap(
                  spacing: 6,
                  children: [
                    _pdfPill('Academic year: ${DateTime.now().year}/${DateTime.now().year + 1}'),
                    _pdfPill('$examType1 + $examType2'),
                    _pdfPill('Scope: ${selectedClass ?? "All Classes"}'),
                    _pdfPill(
                      _examMaxMark(examType1) == _examMaxMark(examType2)
                          ? 'Max mark: ${_examMaxMark(examType1)}'
                          : 'Max mark: ${_examMaxMark(examType1)} / ${_examMaxMark(examType2)}',
                    ),
                    _pdfPill('Type: Marks entered'),
                    _pdfPill('Prepared by: Exam Office'),
                  ],
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 10),
          // KPI Row
          pw.Row(
            children: [
              _pdfKpi('TOTAL STUDENTS', '${students.length}', borderGrey),
              pw.SizedBox(width: 6),
              _pdfKpi('CLASSES', '${classes.length}', borderGrey),
              pw.SizedBox(width: 6),
              _pdfKpi('${examType1.toUpperCase()} MARKS', '$entered1 / $totalExpected', borderGrey),
              pw.SizedBox(width: 6),
              _pdfKpi('${examType2.toUpperCase()} MARKS', '$entered2 / $totalExpected', borderGrey),
              pw.SizedBox(width: 6),
              _pdfKpi('GENERATED', generatedStr, borderGrey),
            ],
          ),
          pw.SizedBox(height: 12),

          // Class Tables
          ...classes.expand((cls) {
            final clsStudents = students
                .where((s) => s.className.trim().toLowerCase() == cls.trim().toLowerCase())
                .toList();
            if (clsStudents.isEmpty) return <pw.Widget>[];

            return [
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Class: $cls', style: pw.TextStyle(color: navy, fontSize: 12, fontWeight: pw.FontWeight.bold)),
                  pw.Container(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: pw.BoxDecoration(
                      color: greenBg,
                      borderRadius: pw.BorderRadius.circular(10),
                      border: pw.Border.all(color: greenBorder, width: 0.6),
                    ),
                    child: pw.Text(
                      '${clsStudents.length} student(s)',
                      style: pw.TextStyle(color: greenText, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 5),
              // TIER 1 GROUPED HEADER
              pw.Row(
                children: [
                  _pdfFixedHdr('#', colNumW, 18, navy),
                  _pdfFixedHdr('Student ID', colIdW, 18, navy),
                  _pdfFixedHdr('Student name', colNameW, 18, navy, align: pw.Alignment.centerLeft),
                  _pdfFixedHdr(examType1, subjW * subjCount, 18, blue),
                  _pdfFixedHdr('$t1Short Total', colTot1W, 18, navyDark),
                  _pdfFixedHdr(examType2, subjW * subjCount, 18, teal),
                  _pdfFixedHdr('$t2Short Total', colTot2W, 18, tealDark),
                  _pdfFixedHdr('Final Total', colFinalW, 18, purple),
                ],
              ),
              // TIER 2 SUBJECT HEADER + DATA TABLE
              pw.Table(
                columnWidths: pdfColWidths,
                border: pw.TableBorder.all(color: borderGrey, width: 0.5),
                children: [
                  pw.TableRow(
                    children: [
                      _pdfHdr('', navy),
                      _pdfHdr('', navy),
                      _pdfHdr('', navy),
                      ...widget.subjects.map((s) => _pdfHdr(_shortSubject(s), blue)),
                      _pdfHdr('', navyDark),
                      ...widget.subjects.map((s) => _pdfHdr(_shortSubject(s), teal)),
                      _pdfHdr('', tealDark),
                      _pdfHdr('', purple),
                    ],
                  ),
                  // Student rows
                  ...List.generate(clsStudents.length, (i) {
                    final s = clsStudents[i];
                    final bg = i.isEven ? PdfColors.white : rowAlt;
                    final sId = s.id?.toString() ?? s.idString;
                    final t1 = _getExamTotal(s, examType1);
                    final t2 = _getExamTotal(s, examType2);
                    final grand = _studentGrandTotal(s);

                    return pw.TableRow(
                      decoration: pw.BoxDecoration(color: bg),
                      children: [
                        _pdfCell('${i + 1}'),
                        _pdfCell(sId),
                        _pdfCell(s.name, align: pw.Alignment.centerLeft, bold: true),
                        ...widget.subjects.map((subj) => _pdfCell(_formatNum(_getScore(s, examType1, subj)))),
                        _pdfCell(_formatNum(t1), bold: true, color: blue),
                        ...widget.subjects.map((subj) => _pdfCell(_formatNum(_getScore(s, examType2, subj)))),
                        _pdfCell(_formatNum(t2), bold: true, color: teal),
                        _pdfCell(_formatNum(grand), bold: true, color: crimson),
                      ],
                    );
                  }),
                ],
              ),
              pw.SizedBox(height: 14),
            ];
          }),

          pw.SizedBox(height: 12),
          // Signature Box
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            decoration: pw.BoxDecoration(border: pw.Border.all(color: borderGrey)),
            child: pw.Column(
              children: [
                pw.Row(
                  children: [
                    _pdfSig('HEAD TEACHER SIGNATURE'),
                    pw.SizedBox(width: 24),
                    _pdfSig('EXAM OFFICER SIGNATURE'),
                    pw.SizedBox(width: 24),
                    _pdfSig('DATE'),
                  ],
                ),
                pw.SizedBox(height: 12),
                pw.Text(
                  'Confidential — for official school use only. National Education System.',
                  style: const pw.TextStyle(color: PdfColors.grey600, fontSize: 8),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    await Printing.layoutPdf(onLayout: (format) async => pdf.save());
  }

  pw.Widget _pdfPill(String text) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: pw.BoxDecoration(
        color: PdfColor.fromInt(0x28FFFFFF),
        borderRadius: pw.BorderRadius.circular(10),
        border: pw.Border.all(color: PdfColor.fromInt(0x55FFFFFF), width: 0.5),
      ),
      child: pw.Text(text, style: const pw.TextStyle(color: PdfColors.white, fontSize: 7.5)),
    );
  }

  pw.Widget _pdfKpi(String label, String val, PdfColor border) {
    return pw.Expanded(
      child: pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: border, width: 0.7),
          borderRadius: pw.BorderRadius.circular(4),
        ),
        child: pw.Column(
          children: [
            pw.Text(label, style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 7)),
            pw.SizedBox(height: 3),
            pw.Text(val, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  pw.Widget _pdfFixedHdr(String text, double width, double height, PdfColor bg, {pw.Alignment align = pw.Alignment.center}) {
    return pw.Container(
      width: width,
      height: height,
      padding: const pw.EdgeInsets.symmetric(horizontal: 3),
      alignment: align,
      decoration: pw.BoxDecoration(
        color: bg,
        border: pw.Border.all(color: PdfColor.fromInt(0x44FFFFFF), width: 0.4),
      ),
      child: pw.Text(
        text,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(color: PdfColors.white, fontSize: 6.8, fontWeight: pw.FontWeight.bold),
      ),
    );
  }

  pw.Widget _pdfHdr(String text, PdfColor bg, {pw.Alignment align = pw.Alignment.center}) {
    return pw.Container(
      color: bg,
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 4),
      alignment: align,
      child: pw.Text(
        text,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(color: PdfColors.white, fontSize: 6.8, fontWeight: pw.FontWeight.bold),
      ),
    );
  }

  pw.Widget _pdfCell(String text, {pw.Alignment align = pw.Alignment.center, bool bold = false, PdfColor color = PdfColors.black}) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 4),
      alignment: align,
      child: pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: 6.8,
          color: color,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }

  pw.Widget _pdfSig(String label) {
    return pw.Expanded(
      child: pw.Column(
        children: [
          pw.SizedBox(height: 18),
          pw.Container(height: 1, color: PdfColors.black),
          pw.SizedBox(height: 4),
          pw.Text(label, style: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)),
        ],
      ),
    );
  }

  void _showAcademicPerformanceDialog(List<StudentModel> students) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        insetPadding: const EdgeInsets.all(20),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 1050),
          padding: const EdgeInsets.all(20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Academic Performance Overview',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF1E3A8A)),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const Divider(),
                const SizedBox(height: 8),
                _buildAcademicPerformanceOverview(students),
              ],
            ),
          ),
        ),
      ),
    );
  }

  ({String grade, String remark}) _gradeAndRemark(num? score, int maxPerSubj) {
    if (score == null || maxPerSubj <= 0) {
      return (grade: '-', remark: 'Pending');
    }
    final pct = (score / maxPerSubj) * 100;
    if (pct >= 85) return (grade: 'A', remark: 'Excellent');
    if (pct >= 70) return (grade: 'B', remark: 'Very Good');
    if (pct >= 55) return (grade: 'C', remark: 'Good');
    if (pct >= 45) return (grade: 'D', remark: 'Fair');
    return (grade: 'F', remark: 'Poor');
  }

  int _computeStudentRank(StudentModel target, List<StudentModel> classStudents, String examType) {
    final sorted = List<StudentModel>.from(classStudents)
      ..sort((a, b) => _getExamTotal(b, examType).compareTo(_getExamTotal(a, examType)));
    final tId = target.id ?? int.tryParse(target.idString) ?? target.hashCode;
    for (int i = 0; i < sorted.length; i++) {
      final sId = sorted[i].id ?? int.tryParse(sorted[i].idString) ?? sorted[i].hashCode;
      if (sId == tId) return i + 1;
    }
    return 1;
  }

  void _showIndividualStudentReportDialog(
    StudentModel student,
    List<StudentModel> classStudents,
    String schoolName,
  ) {
    String selectedTerm = examType1;
    final String sIdKey = student.id?.toString() ?? student.idString;
    final String classKey = student.className.trim().toLowerCase();
    final String normStudentName = student.name.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

    int absentCount = _absentCountsByClass[classKey]?[normStudentName] ?? 0;

    // Read synchronously from localStorage so dialog opens INSTANTLY (0ms delay!)
    final String savedSection = ApiService.readStorage('student_section_$sIdKey') ?? '';
    final String savedAssignments = ApiService.readStorage('student_assignments_$sIdKey') ?? 'A';

    final sectionCtrl = TextEditingController(
      text: savedSection.isNotEmpty
          ? savedSection
          : (student.neighbor.isNotEmpty ? student.neighbor : student.district),
    );
    final principalCtrl = TextEditingController(text: _principalName);
    final headOfExamsCtrl = TextEditingController(text: _headOfExamsName);
    final emailCtrl = TextEditingController(text: _schoolEmail);
    final assignmentsCtrl = TextEditingController(text: savedAssignments.isNotEmpty ? savedAssignments : 'A');

    bool backgroundSynced = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          if (!backgroundSynced) {
            backgroundSynced = true;
            // Fetch absent count & server settings asynchronously in background without blocking!
            if (!_absentCountsByClass.containsKey(classKey)) {
              ApiService.getClassAbsentCounts(student.className).then((counts) {
                _absentCountsByClass[classKey] = counts;
                final newAbsent = counts[normStudentName] ?? 0;
                if (newAbsent != absentCount && ctx.mounted) {
                  setDlgState(() => absentCount = newAbsent);
                }
              });
            }
            if (savedSection.isEmpty) {
              ApiService.getPersistentSetting('student_section_$sIdKey').then((val) {
                if (val != null && val.isNotEmpty && ctx.mounted && sectionCtrl.text.trim() != val) {
                  setDlgState(() => sectionCtrl.text = val);
                }
              });
            }
            if (savedAssignments == 'A') {
              ApiService.getPersistentSetting('student_assignments_$sIdKey').then((val) {
                if (val != null && val.isNotEmpty && ctx.mounted && assignmentsCtrl.text.trim() != val) {
                  setDlgState(() => assignmentsCtrl.text = val);
                }
              });
            }
          }
          final int maxPerSubj = _examMaxMark(selectedTerm);
          final num passMark = maxPerSubj / 2;
          final int totalMax = widget.subjects.length * maxPerSubj;
          final num obtainedTotal = _getExamTotal(student, selectedTerm);
          final double average = widget.subjects.isNotEmpty ? obtainedTotal / widget.subjects.length : 0;
          final overallEval = _gradeAndRemark(average, maxPerSubj);
          final int rank = _computeStudentRank(student, classStudents, selectedTerm);
          final String dateStr = DateFormat('dd-MMM-yyyy').format(DateTime.now());
          final String acadYear = '${DateTime.now().year}-${DateTime.now().year + 1}';

          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 880),
              color: const Color(0xFFF1F5F9),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Dialog Toolbar (Not part of printed paper)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: const BoxDecoration(
                      color: Color(0xFF0F172A),
                      borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
                    ),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.description_outlined, color: Colors.white, size: 18),
                            const SizedBox(width: 8),
                            Text(
                              student.name,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: DropdownButton<String>(
                                value: selectedTerm,
                                underline: const SizedBox(),
                                isDense: true,
                                items: _reportExamTypes
                                    .map((e) => DropdownMenuItem(value: e, child: Text(e, style: const TextStyle(fontSize: 12))))
                                    .toList(),
                                onChanged: (val) {
                                  if (val != null) setDlgState(() => selectedTerm = val);
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () => _pickSchoolLogo(onUpdated: () => setDlgState(() {})),
                              icon: const Icon(Icons.add_photo_alternate_outlined, size: 15, color: Colors.white),
                              label: Text(
                                _schoolLogoBytes != null ? 'Beddel Logo' : 'Soo gali Logo',
                                style: const TextStyle(color: Colors.white, fontSize: 11.5),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: Colors.white54),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton.icon(
                              onPressed: () {
                                _principalName = principalCtrl.text.trim();
                                _headOfExamsName = headOfExamsCtrl.text.trim();
                                _schoolEmail = emailCtrl.text.trim();
                                ApiService.savePersistentSetting('school_principal_name', _principalName);
                                ApiService.savePersistentSetting('school_head_of_exams_name', _headOfExamsName);
                                ApiService.savePersistentSetting('school_report_email', _schoolEmail);
                                ApiService.savePersistentSetting('student_section_$sIdKey', sectionCtrl.text.trim());
                                ApiService.savePersistentSetting('student_assignments_$sIdKey', assignmentsCtrl.text.trim());
                                _printIndividualStudentPdf(
                                  student: student,
                                  classStudents: classStudents,
                                  schoolName: schoolName,
                                  selectedTerm: selectedTerm,
                                  sectionText: sectionCtrl.text.trim(),
                                  principalName: _principalName,
                                  headOfExamsName: _headOfExamsName,
                                  schoolEmail: _schoolEmail,
                                  absentCount: absentCount,
                                  assignmentsText: assignmentsCtrl.text.trim().isEmpty ? 'A' : assignmentsCtrl.text.trim(),
                                );
                              },
                              icon: const Icon(Icons.print, size: 16),
                              label: const Text('Print / PDF', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0D9488),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              ),
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              onPressed: () => Navigator.pop(ctx),
                              icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // Manual Edit Strip (Section, Principal Name, Head of Exams, Email, Assignments)
                  Container(
                    width: double.infinity,
                    color: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: 130,
                          height: 36,
                          child: TextField(
                            controller: sectionCtrl,
                            onChanged: (v) {
                              ApiService.savePersistentSetting('student_section_$sIdKey', v.trim());
                              setDlgState(() {});
                            },
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(
                              labelText: 'Section',
                              labelStyle: const TextStyle(fontSize: 11),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 175,
                          height: 36,
                          child: TextField(
                            controller: headOfExamsCtrl,
                            onChanged: (v) {
                              _headOfExamsName = v.trim();
                              ApiService.savePersistentSetting('school_head_of_exams_name', _headOfExamsName);
                              setDlgState(() {});
                            },
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(
                              labelText: 'Head of Exams',
                              labelStyle: const TextStyle(fontSize: 11),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 175,
                          height: 36,
                          child: TextField(
                            controller: principalCtrl,
                            onChanged: (v) {
                              _principalName = v.trim();
                              ApiService.savePersistentSetting('school_principal_name', _principalName);
                              setDlgState(() {});
                            },
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(
                              labelText: 'Magaca Maamulaha',
                              labelStyle: const TextStyle(fontSize: 11),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 185,
                          height: 36,
                          child: TextField(
                            controller: emailCtrl,
                            onChanged: (v) {
                              _schoolEmail = v.trim();
                              ApiService.savePersistentSetting('school_report_email', _schoolEmail);
                              setDlgState(() {});
                            },
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(
                              labelText: 'Email-ka Iskuulka',
                              labelStyle: const TextStyle(fontSize: 11),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 110,
                          height: 36,
                          child: TextField(
                            controller: assignmentsCtrl,
                            onChanged: (v) {
                              ApiService.savePersistentSetting('student_assignments_$sIdKey', v.trim());
                              setDlgState(() {});
                            },
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(
                              labelText: 'Assignments',
                              labelStyle: const TextStyle(fontSize: 11),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Printable Paper Preview matching the 2 uploaded photos 100%
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(18),
                      child: Container(
                        padding: const EdgeInsets.all(28),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          border: Border.all(color: const Color(0xFF94A3B8), width: 2.0),
                          boxShadow: [
                            BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 14, offset: const Offset(0, 4)),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Top Header: Left School Logo | School Name | Right School Logo
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                // Left School Logo
                                GestureDetector(
                                  onTap: () => _pickSchoolLogo(onUpdated: () => setDlgState(() {})),
                                  child: Container(
                                    width: 88,
                                    height: 88,
                                    decoration: BoxDecoration(
                                      border: _schoolLogoBytes == null ? Border.all(color: Colors.grey.shade300) : null,
                                      borderRadius: BorderRadius.circular(6),
                                      color: _schoolLogoBytes == null ? Colors.grey.shade50 : Colors.transparent,
                                    ),
                                    child: _schoolLogoBytes != null
                                        ? ClipRRect(
                                            borderRadius: BorderRadius.circular(5),
                                            child: Image.memory(_schoolLogoBytes!, fit: BoxFit.contain),
                                          )
                                        : const Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.add_photo_alternate_outlined, size: 24, color: Colors.grey),
                                              Text('LOGO 1', style: TextStyle(fontSize: 9, color: Colors.grey, fontWeight: FontWeight.bold)),
                                            ],
                                          ),
                                  ),
                                ),
                                const SizedBox(width: 14),
                                // School Name (Slightly smaller bold header)
                                Expanded(
                                  child: Column(
                                    children: [
                                      Text(
                                        schoolName.toUpperCase(),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          fontSize: 22,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF1E293B),
                                          letterSpacing: 1.0,
                                          height: 1.15,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      const Text(
                                        'Region: Maroodijeex | District: Hargaysa | Official Examination Office',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(fontSize: 11.5, color: Color(0xFF475569), fontWeight: FontWeight.w600),
                                      ),
                                      if (emailCtrl.text.trim().isNotEmpty) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          emailCtrl.text.trim(),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: Color(0xFF1E3A8A),
                                            fontWeight: FontWeight.w600,
                                            decoration: TextDecoration.underline,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 14),
                                // Right School Logo
                                GestureDetector(
                                  onTap: () => _pickSchoolLogo(onUpdated: () => setDlgState(() {})),
                                  child: Container(
                                    width: 88,
                                    height: 88,
                                    decoration: BoxDecoration(
                                      border: _schoolLogoBytes == null ? Border.all(color: Colors.grey.shade300) : null,
                                      borderRadius: BorderRadius.circular(6),
                                      color: _schoolLogoBytes == null ? Colors.grey.shade50 : Colors.transparent,
                                    ),
                                    child: _schoolLogoBytes != null
                                        ? ClipRRect(
                                            borderRadius: BorderRadius.circular(5),
                                            child: Image.memory(_schoolLogoBytes!, fit: BoxFit.contain),
                                          )
                                        : const Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.add_photo_alternate_outlined, size: 24, color: Colors.grey),
                                              Text('LOGO 2', style: TextStyle(fontSize: 9, color: Colors.grey, fontWeight: FontWeight.bold)),
                                            ],
                                          ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),

                            // Centered EXAMINATION REPORT Dark Bar + Date
                            Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 6),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF334155),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                                child: const Text(
                                  'EXAMINATION REPORT',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 1.8,
                                  ),
                                ),
                              ),
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Padding(
                                padding: const EdgeInsets.only(top: 4, bottom: 8),
                                child: Text(
                                  'Date: $dateStr',
                                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),

                            // 3-Row Student Info Table (100% matching photo: no Phone column, merged Name row, Grade word vs Class code)
                            Container(
                              decoration: BoxDecoration(border: Border.all(color: Colors.black87, width: 0.9)),
                              child: Column(
                                children: [
                                  Table(
                                    border: const TableBorder(
                                      verticalInside: BorderSide(color: Colors.black87, width: 0.8),
                                      bottom: BorderSide(color: Colors.black87, width: 0.8),
                                    ),
                                    columnWidths: const {
                                      0: FlexColumnWidth(1.4),
                                      1: FlexColumnWidth(1.4),
                                      2: FlexColumnWidth(1.0),
                                      3: FlexColumnWidth(1.5),
                                      4: FlexColumnWidth(1.5),
                                      5: FlexColumnWidth(1.5),
                                    },
                                    children: [
                                      TableRow(children: [
                                        _paperCell('Student ID No.', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell(student.id?.toString() ?? student.idString),
                                        _paperCell('Grade', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell(_gradeWord(student.className), bold: true),
                                        _paperCell('Academic Year', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell(acadYear),
                                      ]),
                                    ],
                                  ),
                                  Table(
                                    border: const TableBorder(
                                      verticalInside: BorderSide(color: Colors.black87, width: 0.8),
                                      bottom: BorderSide(color: Colors.black87, width: 0.8),
                                    ),
                                    columnWidths: const {
                                      0: FlexColumnWidth(1.4),
                                      1: FlexColumnWidth(3.9),
                                      2: FlexColumnWidth(1.5),
                                      3: FlexColumnWidth(1.5),
                                    },
                                    children: [
                                      TableRow(children: [
                                        _paperCell('Name', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell(student.name, bold: true),
                                        _paperCell('Academic Term', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell(selectedTerm, bold: true),
                                      ]),
                                    ],
                                  ),
                                  Table(
                                    border: const TableBorder(
                                      verticalInside: BorderSide(color: Colors.black87, width: 0.8),
                                    ),
                                    columnWidths: const {
                                      0: FlexColumnWidth(1.4),
                                      1: FlexColumnWidth(1.4),
                                      2: FlexColumnWidth(1.0),
                                      3: FlexColumnWidth(1.5),
                                      4: FlexColumnWidth(1.5),
                                      5: FlexColumnWidth(1.5),
                                    },
                                    children: [
                                      TableRow(children: [
                                        _paperCell('Class', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell(student.className, bold: true),
                                        _paperCell('Shift', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell('Morning'),
                                        _paperCell('Section', bold: true, bg: const Color(0xFFF1F5F9)),
                                        _paperCell(sectionCtrl.text.trim()),
                                      ]),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),

                            // 4-Column Subjects & Marks Table
                            Table(
                              border: TableBorder.all(color: Colors.black87, width: 0.8),
                              columnWidths: const {
                                0: FlexColumnWidth(2.2),
                                1: FlexColumnWidth(1.8),
                                2: FlexColumnWidth(1.0),
                                3: FlexColumnWidth(1.8),
                              },
                              children: [
                                TableRow(
                                  decoration: const BoxDecoration(color: Color(0xFFE2E8F0)),
                                  children: [
                                    _paperCell('Subjects', bold: true, align: Alignment.center),
                                    _paperCell('$selectedTerm\nResults', bold: true, align: Alignment.center),
                                    _paperCell('Grade', bold: true, align: Alignment.center),
                                    _paperCell('Remarks', bold: true, align: Alignment.center),
                                  ],
                                ),
                                TableRow(children: [
                                  _paperCell('Maximum Marks', bold: true, align: Alignment.center),
                                  _paperCell('$maxPerSubj', bold: true, align: Alignment.center),
                                  _paperCell('', align: Alignment.center),
                                  _paperCell('', align: Alignment.center),
                                ]),
                                TableRow(children: [
                                  _paperCell('Pass Marks', bold: true, align: Alignment.center),
                                  _paperCell(_formatNum(passMark), bold: true, align: Alignment.center),
                                  _paperCell('', align: Alignment.center),
                                  _paperCell('', align: Alignment.center),
                                ]),
                                ...widget.subjects.map((subj) {
                                  final sc = _getScore(student, selectedTerm, subj);
                                  final eval = _gradeAndRemark(sc, maxPerSubj);
                                  return TableRow(children: [
                                    _paperCell(subj, bold: true, align: Alignment.center),
                                    _paperCell(_formatNum(sc), align: Alignment.center),
                                    _paperCell(eval.grade, bold: true, align: Alignment.center),
                                    _paperCell(eval.remark, align: Alignment.center),
                                  ]);
                                }),
                                TableRow(
                                  decoration: const BoxDecoration(color: Color(0xFFF8FAFC)),
                                  children: [
                                    Container(
                                      height: 36,
                                      alignment: Alignment.center,
                                      child: const Text('TOTAL', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                    ),
                                    SizedBox(
                                      height: 36,
                                      child: CustomPaint(
                                        painter: _DiagonalSlashPainter(),
                                        child: Stack(
                                          children: [
                                            Positioned(
                                              top: 3,
                                              left: 12,
                                              child: Text(
                                                _formatNum(obtainedTotal),
                                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                            Positioned(
                                              bottom: 3,
                                              right: 12,
                                              child: Text(
                                                '$totalMax',
                                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    _paperCell('', align: Alignment.center),
                                    _paperCell('', align: Alignment.center),
                                  ],
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),

                            // 6-Column Summary Strip
                            Table(
                              border: TableBorder.all(color: Colors.black87, width: 0.8),
                              children: [
                                TableRow(
                                  decoration: const BoxDecoration(color: Color(0xFFF1F5F9)),
                                  children: [
                                    _paperCell('Discipline Record', bold: true, align: Alignment.center),
                                    _paperCell('Total Marks', bold: true, align: Alignment.center),
                                    _paperCell('Absenteeism', bold: true, align: Alignment.center),
                                    _paperCell('Average', bold: true, align: Alignment.center),
                                    _paperCell('Grade', bold: true, align: Alignment.center),
                                    _paperCell('Rank', bold: true, align: Alignment.center),
                                  ],
                                ),
                                TableRow(children: [
                                  _paperCell('0', align: Alignment.center),
                                  _paperCell(_formatNum(obtainedTotal), bold: true, align: Alignment.center),
                                  _paperCell('$absentCount', bold: true, align: Alignment.center),
                                  _paperCell(average.toStringAsFixed(2), bold: true, align: Alignment.center),
                                  _paperCell(overallEval.grade, bold: true, align: Alignment.center),
                                  _paperCell('$rank', bold: true, align: Alignment.center),
                                ]),
                              ],
                            ),
                            const SizedBox(height: 10),

                            // 2x2 Conduct Grid
                            Table(
                              border: TableBorder.all(color: Colors.black87, width: 0.8),
                              columnWidths: const {
                                0: FlexColumnWidth(2.2),
                                1: FlexColumnWidth(0.8),
                                2: FlexColumnWidth(2.4),
                                3: FlexColumnWidth(0.8),
                              },
                              children: [
                                TableRow(children: [
                                  _paperCell('Punctuality:', bold: true, align: Alignment.center),
                                  _paperCell('A', bold: true, align: Alignment.center),
                                  _paperCell('Courtesy:', bold: true, align: Alignment.center),
                                  _paperCell('A', bold: true, align: Alignment.center),
                                ]),
                                TableRow(children: [
                                  _paperCell('Comprehension:', bold: true, align: Alignment.center),
                                  _paperCell('A', bold: true, align: Alignment.center),
                                  _paperCell('Exercises / Assignments :', bold: true, align: Alignment.center),
                                  _paperCell(assignmentsCtrl.text.trim().isEmpty ? 'A' : assignmentsCtrl.text.trim(), bold: true, align: Alignment.center),
                                ]),
                              ],
                            ),
                            const SizedBox(height: 22),

                            // Signatures matching photo
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text("Head teacher's Sign. _____________________", style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 16),
                                    const Text("Head of Exams", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                    if (headOfExamsCtrl.text.trim().isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        headOfExamsCtrl.text.trim(),
                                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                                      ),
                                    ],
                                  ],
                                ),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    const Text("Form Master's Sign. _____________________", style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 16),
                                    const Text("School Principal Sign.", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                    if (principalCtrl.text.trim().isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        principalCtrl.text.trim(),
                                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _paperCell(String text, {bool bold = false, Alignment align = Alignment.centerLeft, Color? bg}) {
    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      alignment: align,
      child: Text(
        text,
        textAlign: align == Alignment.center ? TextAlign.center : TextAlign.left,
        style: TextStyle(
          fontSize: 12,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
          color: Colors.black87,
        ),
      ),
    );
  }

  Future<void> _printIndividualStudentPdf({
    required StudentModel student,
    required List<StudentModel> classStudents,
    required String schoolName,
    required String selectedTerm,
    required String sectionText,
    required String principalName,
    required String headOfExamsName,
    required String schoolEmail,
    required int absentCount,
    required String assignmentsText,
  }) async {
    final pdf = pw.Document();
    final int maxPerSubj = _examMaxMark(selectedTerm);
    final num passMark = maxPerSubj / 2;
    final int totalMax = widget.subjects.length * maxPerSubj;
    final num obtainedTotal = _getExamTotal(student, selectedTerm);
    final double average = widget.subjects.isNotEmpty ? obtainedTotal / widget.subjects.length : 0;
    final overallEval = _gradeAndRemark(average, maxPerSubj);
    final int rank = _computeStudentRank(student, classStudents, selectedTerm);
    final String dateStr = DateFormat('dd-MMM-yyyy').format(DateTime.now());
    final String acadYear = '${DateTime.now().year}-${DateTime.now().year + 1}';

    final pw.MemoryImage? logoImg = _cachedPdfLogo ?? (_schoolLogoBytes != null ? pw.MemoryImage(_schoolLogoBytes!) : null);
    final headerBg = PdfColor.fromHex('#F1F5F9');
    final subHdrBg = PdfColor.fromHex('#E2E8F0');
    final darkBar = PdfColor.fromHex('#334155');

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(18),
        build: (context) => pw.Container(
          padding: const pw.EdgeInsets.all(20),
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: PdfColor.fromHex('#64748B'), width: 2.0),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              // Header: Left School Logo | School Name | Right School Logo
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  pw.Container(
                    width: 76,
                    height: 76,
                    decoration: logoImg == null
                        ? pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400, width: 0.6))
                        : null,
                    alignment: pw.Alignment.center,
                    child: logoImg != null
                        ? pw.Image(logoImg, fit: pw.BoxFit.contain)
                        : pw.Text('LOGO 1', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600)),
                  ),
                  pw.SizedBox(width: 12),
                  pw.Expanded(
                    child: pw.Column(
                      children: [
                        pw.Text(
                          schoolName.toUpperCase(),
                          textAlign: pw.TextAlign.center,
                          style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold, color: darkBar, letterSpacing: 1.0),
                        ),
                        pw.SizedBox(height: 4),
                        pw.Text(
                          'Region: Maroodijeex | District: Hargaysa | Official Examination Office',
                          textAlign: pw.TextAlign.center,
                          style: pw.TextStyle(fontSize: 10, color: PdfColors.grey800, fontWeight: pw.FontWeight.bold),
                        ),
                        if (schoolEmail.isNotEmpty) ...[
                          pw.SizedBox(height: 3),
                          pw.Text(
                            schoolEmail,
                            textAlign: pw.TextAlign.center,
                            style: pw.TextStyle(
                              fontSize: 10,
                              color: PdfColor.fromHex('#1E3A8A'),
                              fontWeight: pw.FontWeight.bold,
                              decoration: pw.TextDecoration.underline,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  pw.SizedBox(width: 12),
                  pw.Container(
                    width: 76,
                    height: 76,
                    decoration: logoImg == null
                        ? pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400, width: 0.6))
                        : null,
                    alignment: pw.Alignment.center,
                    child: logoImg != null
                        ? pw.Image(logoImg, fit: pw.BoxFit.contain)
                        : pw.Text('LOGO 2', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600)),
                  ),
                ],
              ),
              pw.SizedBox(height: 12),

              // EXAMINATION REPORT banner
              pw.Center(
                child: pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 36, vertical: 6),
                  color: darkBar,
                  child: pw.Text(
                    'EXAMINATION REPORT',
                    style: pw.TextStyle(color: PdfColors.white, fontSize: 14, fontWeight: pw.FontWeight.bold),
                  ),
                ),
              ),
              pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 5, bottom: 10),
                  child: pw.Text('Date: $dateStr', style: const pw.TextStyle(fontSize: 10)),
                ),
              ),

              // Student Info Table (100% matching photo: no Phone column, merged Name row, Grade word vs Class code)
              pw.Container(
                decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.black, width: 0.8)),
                child: pw.Column(
                  children: [
                    pw.Table(
                      border: const pw.TableBorder(
                        verticalInside: pw.BorderSide(color: PdfColors.black, width: 0.7),
                        bottom: pw.BorderSide(color: PdfColors.black, width: 0.7),
                      ),
                      columnWidths: {
                        0: const pw.FlexColumnWidth(1.4),
                        1: const pw.FlexColumnWidth(1.4),
                        2: const pw.FlexColumnWidth(1.0),
                        3: const pw.FlexColumnWidth(1.5),
                        4: const pw.FlexColumnWidth(1.5),
                        5: const pw.FlexColumnWidth(1.5),
                      },
                      children: [
                        pw.TableRow(children: [
                          _pdfPaperCell('Student ID No.', bold: true, bg: headerBg),
                          _pdfPaperCell(student.id?.toString() ?? student.idString),
                          _pdfPaperCell('Grade', bold: true, bg: headerBg),
                          _pdfPaperCell(_gradeWord(student.className), bold: true),
                          _pdfPaperCell('Academic Year', bold: true, bg: headerBg),
                          _pdfPaperCell(acadYear),
                        ]),
                      ],
                    ),
                    pw.Table(
                      border: const pw.TableBorder(
                        verticalInside: pw.BorderSide(color: PdfColors.black, width: 0.7),
                        bottom: pw.BorderSide(color: PdfColors.black, width: 0.7),
                      ),
                      columnWidths: {
                        0: const pw.FlexColumnWidth(1.4),
                        1: const pw.FlexColumnWidth(3.9),
                        2: const pw.FlexColumnWidth(1.5),
                        3: const pw.FlexColumnWidth(1.5),
                      },
                      children: [
                        pw.TableRow(children: [
                          _pdfPaperCell('Name', bold: true, bg: headerBg),
                          _pdfPaperCell(student.name, bold: true),
                          _pdfPaperCell('Academic Term', bold: true, bg: headerBg),
                          _pdfPaperCell(selectedTerm, bold: true),
                        ]),
                      ],
                    ),
                    pw.Table(
                      border: const pw.TableBorder(
                        verticalInside: pw.BorderSide(color: PdfColors.black, width: 0.7),
                      ),
                      columnWidths: {
                        0: const pw.FlexColumnWidth(1.4),
                        1: const pw.FlexColumnWidth(1.4),
                        2: const pw.FlexColumnWidth(1.0),
                        3: const pw.FlexColumnWidth(1.5),
                        4: const pw.FlexColumnWidth(1.5),
                        5: const pw.FlexColumnWidth(1.5),
                      },
                      children: [
                        pw.TableRow(children: [
                          _pdfPaperCell('Class', bold: true, bg: headerBg),
                          _pdfPaperCell(student.className, bold: true),
                          _pdfPaperCell('Shift', bold: true, bg: headerBg),
                          _pdfPaperCell('Morning'),
                          _pdfPaperCell('Section', bold: true, bg: headerBg),
                          _pdfPaperCell(sectionText),
                        ]),
                      ],
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 12),

              // Subjects & Results Table
              pw.Table(
                border: pw.TableBorder.all(color: PdfColors.black, width: 0.7),
                columnWidths: {
                  0: const pw.FlexColumnWidth(2.2),
                  1: const pw.FlexColumnWidth(1.8),
                  2: const pw.FlexColumnWidth(1.0),
                  3: const pw.FlexColumnWidth(1.8),
                },
                children: [
                  pw.TableRow(
                    decoration: pw.BoxDecoration(color: subHdrBg),
                    children: [
                      _pdfPaperCell('Subjects', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('$selectedTerm\nResults', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('Grade', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('Remarks', bold: true, align: pw.Alignment.center),
                    ],
                  ),
                  pw.TableRow(children: [
                    _pdfPaperCell('Maximum Marks', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('$maxPerSubj', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('', align: pw.Alignment.center),
                    _pdfPaperCell('', align: pw.Alignment.center),
                  ]),
                  pw.TableRow(children: [
                    _pdfPaperCell('Pass Marks', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell(_formatNum(passMark), bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('', align: pw.Alignment.center),
                    _pdfPaperCell('', align: pw.Alignment.center),
                  ]),
                  ...widget.subjects.map((subj) {
                    final sc = _getScore(student, selectedTerm, subj);
                    final eval = _gradeAndRemark(sc, maxPerSubj);
                    return pw.TableRow(children: [
                      _pdfPaperCell(subj, bold: true, align: pw.Alignment.center),
                      _pdfPaperCell(_formatNum(sc), align: pw.Alignment.center),
                      _pdfPaperCell(eval.grade, bold: true, align: pw.Alignment.center),
                      _pdfPaperCell(eval.remark, align: pw.Alignment.center),
                    ]);
                  }),
                  pw.TableRow(
                    decoration: pw.BoxDecoration(color: headerBg),
                    children: [
                      pw.Container(
                        height: 30,
                        alignment: pw.Alignment.center,
                        child: pw.Text('TOTAL', style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold)),
                      ),
                      pw.Container(
                        height: 30,
                        child: pw.Stack(
                          children: [
                            pw.Positioned.fill(
                              child: pw.CustomPaint(
                                child: pw.SizedBox.expand(),
                                painter: (canvas, size) {
                                  canvas
                                    ..setStrokeColor(PdfColors.black)
                                    ..setLineWidth(0.8)
                                    ..moveTo(0, 0)
                                    ..lineTo(size.x, size.y)
                                    ..strokePath();
                                },
                              ),
                            ),
                            pw.Positioned(
                              top: 3,
                              left: 10,
                              child: pw.Text(
                                _formatNum(obtainedTotal),
                                style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
                              ),
                            ),
                            pw.Positioned(
                              bottom: 3,
                              right: 10,
                              child: pw.Text(
                                '$totalMax',
                                style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                      ),
                      _pdfPaperCell('', align: pw.Alignment.center),
                      _pdfPaperCell('', align: pw.Alignment.center),
                    ],
                  ),
                ],
              ),
              pw.SizedBox(height: 12),

              // 6-Column Summary Strip
              pw.Table(
                border: pw.TableBorder.all(color: PdfColors.black, width: 0.7),
                children: [
                  pw.TableRow(
                    decoration: pw.BoxDecoration(color: headerBg),
                    children: [
                      _pdfPaperCell('Discipline Record', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('Total Marks', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('Absenteeism', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('Average', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('Grade', bold: true, align: pw.Alignment.center),
                      _pdfPaperCell('Rank', bold: true, align: pw.Alignment.center),
                    ],
                  ),
                  pw.TableRow(children: [
                    _pdfPaperCell('0', align: pw.Alignment.center),
                    _pdfPaperCell(_formatNum(obtainedTotal), bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('$absentCount', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell(average.toStringAsFixed(2), bold: true, align: pw.Alignment.center),
                    _pdfPaperCell(overallEval.grade, bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('$rank', bold: true, align: pw.Alignment.center),
                  ]),
                ],
              ),
              pw.SizedBox(height: 10),

              // 2x2 Conduct Grid
              pw.Table(
                border: pw.TableBorder.all(color: PdfColors.black, width: 0.7),
                columnWidths: {
                  0: const pw.FlexColumnWidth(2.2),
                  1: const pw.FlexColumnWidth(0.8),
                  2: const pw.FlexColumnWidth(2.4),
                  3: const pw.FlexColumnWidth(0.8),
                },
                children: [
                  pw.TableRow(children: [
                    _pdfPaperCell('Punctuality:', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('A', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('Courtesy:', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('A', bold: true, align: pw.Alignment.center),
                  ]),
                  pw.TableRow(children: [
                    _pdfPaperCell('Comprehension:', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('A', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell('Exercises / Assignments :', bold: true, align: pw.Alignment.center),
                    _pdfPaperCell(assignmentsText, bold: true, align: pw.Alignment.center),
                  ]),
                ],
              ),
              pw.Spacer(),

              // Signatures
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text("Head teacher's Sign. _____________________", style: const pw.TextStyle(fontSize: 10)),
                      pw.SizedBox(height: 14),
                      pw.Text('Head of Exams', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                      if (headOfExamsName.isNotEmpty) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(headOfExamsName, style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold)),
                      ],
                    ],
                  ),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text("Form Master's Sign. _____________________", style: const pw.TextStyle(fontSize: 10)),
                      pw.SizedBox(height: 14),
                      pw.Text('School Principal Sign.', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                      if (principalName.isNotEmpty) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(principalName, style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold)),
                      ],
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    await Printing.layoutPdf(onLayout: (format) async => pdf.save());
  }

  pw.Widget _pdfPaperCell(String text, {bool bold = false, pw.Alignment align = pw.Alignment.centerLeft, PdfColor? bg}) {
    return pw.Container(
      color: bg,
      padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 6.5),
      alignment: align,
      child: pw.Text(
        text,
        textAlign: align == pw.Alignment.center ? pw.TextAlign.center : pw.TextAlign.left,
        style: pw.TextStyle(
          fontSize: 10.5,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }
}

class _DiagonalSlashPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black87
      ..strokeWidth = 0.9;
    canvas.drawLine(Offset(0, size.height), Offset(size.width, 0), paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

