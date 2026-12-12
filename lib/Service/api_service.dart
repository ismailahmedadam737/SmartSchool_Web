import 'dart:convert';
import 'dart:developer';
import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;
import 'package:http/http.dart' as http;
import '../models/student_model.dart';
import '../models/bus_model.dart';

class ApiService {
  static const String baseUrl = "https://smartschool-web.onrender.com/api/students";
  static const String teacherUrl = "https://smartschool-web.onrender.com/api/teachers";
  static const String attendanceUrl = "https://smartschool-web.onrender.com/api/attendance";
  static const String busUrl = "https://smartschool-web.onrender.com/api/buses";
  static const String examUrl = "https://smartschool-web.onrender.com/api/exam";
  static const String expenseUrl = "https://smartschool-web.onrender.com/api/expenses";
  static const String incomeUrl = "https://smartschool-web.onrender.com/api/incomes";
  static const String userUrl = "https://smartschool-web.onrender.com/api/users";

  static int? currentTenantId;
  static String? currentTenantName;
  static String? currentTenantStatus;
  static String? currentTenantExpiresAt;

  static Map<String, String> get _headers {
    final map = <String, String>{"Content-Type": "application/json"};
    if (currentTenantId != null) {
      map["X-Tenant-Id"] = currentTenantId.toString();
    }
    return map;
  }

  static final List<StudentModel> _localStudents = [];
  static final List<Map<String, String>> _localTeachers = [];
  static final List<Bus> _localBuses = [];

  static String _scopedKey(String key) {
    if (currentTenantId != null) {
      return "${key}_$currentTenantId";
    }
    if (currentTenantName != null && currentTenantName!.isNotEmpty) {
      final sanitized = currentTenantName!.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '_');
      return "${key}_$sanitized";
    }
    return key;
  }

  static void saveStorage(String key, String data) => _saveToStorage(key, data);
  static String? readStorage(String key) => _readFromStorage(key);

  static void removeStorage(String key) {
    if (kIsWeb) {
      try {
        web.window.localStorage.removeItem(_scopedKey(key));
      } catch (e) {
        log("LocalStorage remove error: $e");
      }
    }
  }

  static Future<void> savePersistentSetting(String key, dynamic data) async {
    final String strVal = data is String ? data : jsonEncode(data);
    _saveToStorage(key, strVal);

    if (currentTenantId != null) {
      try {
        await http.post(
          Uri.parse("https://smartschool-web.onrender.com/api/settings/$key"),
          headers: _headers,
          body: jsonEncode({"value": strVal}),
        );
      } catch (e) {
        log("Error syncing setting to backend: $e");
      }
    }
  }

  static Future<String?> getPersistentSetting(String key) async {
    String? local = _readFromStorage(key);
    if (currentTenantId != null) {
      if (local == null || local.isEmpty) {
        try {
          final response = await http
              .get(
                Uri.parse("https://smartschool-web.onrender.com/api/settings/$key"),
                headers: _headers,
              )
              .timeout(const Duration(seconds: 4));
          if (response.statusCode == 200) {
            final body = jsonDecode(response.body);
            if (body['value'] != null) {
              String val = body['value'].toString();
              _saveToStorage(key, val);
              return val;
            }
          }
        } catch (e) {
          log("Error fetching setting from backend: $e");
        }
      } else {
        http.get(
          Uri.parse("https://smartschool-web.onrender.com/api/settings/$key"),
          headers: _headers,
        ).then((response) {
          if (response.statusCode == 200) {
            final body = jsonDecode(response.body);
            if (body['value'] != null) {
              String val = body['value'].toString();
              _saveToStorage(key, val);
            }
          }
        }).catchError((e) {
          log("Error fetching setting from backend: $e");
        });
      }
    }
    return local;
  }

  static void _saveToStorage(String key, String data) {
    if (kIsWeb) {
      try {
        web.window.localStorage.setItem(_scopedKey(key), data);
      } catch (e) {
        log("LocalStorage write error: $e");
      }
    }
  }

  static String? _readFromStorage(String key) {
    if (kIsWeb) {
      try {
        return web.window.localStorage.getItem(_scopedKey(key));
      } catch (e) {
        log("LocalStorage read error: $e");
      }
    }
    return null;
  }

  static List<StudentModel>? _cachedStudents;

  // Helitaanka ardayda maxalliga ah isla ilbiriqsiga ugu horreeya (0ms Instant Load)
  static List<StudentModel> getLocalStudentsImmediate() {
    if (_cachedStudents != null && _cachedStudents!.isNotEmpty) {
      return List<StudentModel>.from(_cachedStudents!);
    }
    String? stored = _readFromStorage('local_students');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> list = jsonDecode(stored);
        final res = list.map((item) => StudentModel.fromJson(item)).toList();
        if (res.isNotEmpty) {
          _cachedStudents = res;
          return List<StudentModel>.from(res);
        }
      } catch (_) {}
    }
    return List<StudentModel>.from(_localStudents);
  }

  static Future<List<StudentModel>> getAllStudents({int page = 1, int limit = 20}) async {
    List<StudentModel> results = [];
    try {
      final response = await http
          .get(Uri.parse("$baseUrl/all?page=$page&limit=$limit"), headers: _headers)
          .timeout(const Duration(seconds: 4));
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        results = data.map((json) => StudentModel.fromJson(json)).toList();
        if (results.isNotEmpty) {
          _cachedStudents = results;
        }
      }
    } catch (e) {
      log("Error fetching remote students: $e");
    }

    if (results.isEmpty) {
      // Offline mode: load from LocalStorage
      String? stored = _readFromStorage('local_students');
      if (stored != null && stored.isNotEmpty) {
        try {
          List<dynamic> list = jsonDecode(stored);
          for (var item in list) {
            results.add(StudentModel.fromJson(item));
          }
        } catch (_) {}
      }
      for (var st in _localStudents) {
        if (!results.any((r) => r.name.trim().toLowerCase() == st.name.trim().toLowerCase())) {
          results.add(st);
        }
      }
    } else {
      // Remote data is the single source of truth:
      // Only add pending local students that genuinely have no remote ID and do not exist remotely
      String? stored = _readFromStorage('local_students');
      if (stored != null && stored.isNotEmpty) {
        try {
          List<dynamic> list = jsonDecode(stored);
          for (var item in list) {
            StudentModel st = StudentModel.fromJson(item);
            bool isAlreadyInResults = results.any((r) =>
              (r.id != null && st.id != null && r.id == st.id) ||
              (r.idString.isNotEmpty && st.idString.isNotEmpty && r.idString == st.idString) ||
              (r.name.trim().toLowerCase() == st.name.trim().toLowerCase())
            );
            if (!isAlreadyInResults && (st.id == null || st.id == 0) && st.idString.isEmpty) {
              results.insert(0, st);
            }
          }
        } catch (_) {}
      }
    }

    return results;
  }

  static Future<bool> registerStudent(StudentModel student) async {
    _localStudents.removeWhere((s) => s.name.trim().toLowerCase() == student.name.trim().toLowerCase());
    _localStudents.insert(0, student);

    List<Map<String, dynamic>> currentStored = [];
    String? stored = _readFromStorage('local_students');
    if (stored != null && stored.isNotEmpty) {
      try {
        currentStored = List<Map<String, dynamic>>.from(jsonDecode(stored));
      } catch (_) {}
    }
    currentStored.removeWhere((s) => s['name']?.toString().trim().toLowerCase() == student.name.trim().toLowerCase());
    currentStored.insert(0, student.toJson());
    _saveToStorage('local_students', jsonEncode(currentStored));

    try {
      final response = await http.post(
        Uri.parse("$baseUrl/register"), 
        headers: _headers, 
        body: jsonEncode(student.toJson())
      );
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      log("❌ Register Student Error: $e");
      return true;
    }
  }

  static Future<bool> updateStudent(String id, StudentModel student, {String? oldName}) async {
    // 1. Remove old version from in-memory cache to prevent duplicate listings
    _localStudents.removeWhere((s) =>
      (s.id != null && s.id.toString() == id) ||
      (s.idString.isNotEmpty && s.idString == id) ||
      (oldName != null && oldName.trim().isNotEmpty && s.name.trim().toLowerCase() == oldName.trim().toLowerCase()) ||
      s.name.trim().toLowerCase() == student.name.trim().toLowerCase()
    );
    _localStudents.insert(0, student);

    // 2. Remove old version from LocalStorage
    List<Map<String, dynamic>> currentStored = [];
    String? stored = _readFromStorage('local_students');
    if (stored != null && stored.isNotEmpty) {
      try {
        currentStored = List<Map<String, dynamic>>.from(jsonDecode(stored));
      } catch (_) {}
    }
    currentStored.removeWhere((s) =>
      (s['id'] != null && s['id'].toString() == id) ||
      (s['_id'] != null && s['_id'].toString() == id) ||
      s['student_id']?.toString() == id ||
      (oldName != null && oldName.trim().isNotEmpty && s['name']?.toString().trim().toLowerCase() == oldName.trim().toLowerCase()) ||
      s['name']?.toString().trim().toLowerCase() == student.name.trim().toLowerCase()
    );
    currentStored.insert(0, student.toJson());
    _saveToStorage('local_students', jsonEncode(currentStored));

    // 3. Send update to Backend with tenant headers
    try {
      final payload = student.toJson();
      if (oldName != null && oldName.trim().isNotEmpty) {
        payload['old_name'] = oldName.trim();
        payload['previous_name'] = oldName.trim();
      }
      final body = jsonEncode(payload);

      if (id.isNotEmpty && id != 'null') {
        var response = await http.put(Uri.parse("$baseUrl/update/$id"), headers: _headers, body: body);
        if (response.statusCode == 200 || response.statusCode == 201) return true;

        response = await http.put(Uri.parse("$baseUrl/$id"), headers: _headers, body: body);
        if (response.statusCode == 200 || response.statusCode == 201) return true;

        response = await http.post(Uri.parse("$baseUrl/update/$id"), headers: _headers, body: body);
        if (response.statusCode == 200 || response.statusCode == 201) return true;
      }

      var response = await http.post(Uri.parse("$baseUrl/update"), headers: _headers, body: body);
      return response.statusCode == 200 || response.statusCode == 201;
    } catch (e) {
      log("❌ Update Student Error: $e");
      return true;
    }
  }

  static Future<List<String>> getAllClasses() async {
    try {
      final response = await http
          .get(Uri.parse("$baseUrl/classes/all"), headers: _headers)
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        final list = data.map((c) => c['class_name'].toString()).toList();
        if (list.isNotEmpty) return list;
      }
    } catch (_) {}

    // Fallback degdeg ah oo ka soo saaraya ardayda maxalliga ah (0ms)
    final local = getLocalStudentsImmediate();
    final classesSet = local
        .map((s) => s.className.trim())
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return classesSet;
  }

  static Future<List<dynamic>> getStudentsByClass(String className) async {
    try {
      final response = await http.get(Uri.parse("$baseUrl/class/$className"), headers: _headers);
      if (response.statusCode == 200) return jsonDecode(response.body);
      return [];
    } catch (e) {
      return [];
    }
  }

  static Future<bool> deleteStudent(String id, {String? name}) async {
    final normName = name?.trim().toLowerCase();
    _localStudents.removeWhere((s) =>
        (id.isNotEmpty && s.idString == id) ||
        (normName != null && normName.isNotEmpty && s.name.trim().toLowerCase() == normName));
    _cachedStudents?.removeWhere((s) =>
        (id.isNotEmpty && s.idString == id) ||
        (normName != null && normName.isNotEmpty && s.name.trim().toLowerCase() == normName));
    String? stored = _readFromStorage('local_students');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> list = jsonDecode(stored);
        list.removeWhere((item) {
          final itemId = item['id']?.toString() ?? item['_id']?.toString() ?? '';
          final itemName = item['name']?.toString().trim().toLowerCase() ?? '';
          return (id.isNotEmpty && itemId == id) ||
              (normName != null && normName.isNotEmpty && itemName == normName);
        });
        _saveToStorage('local_students', jsonEncode(list));
      } catch (_) {}
    }
    try {
      final safeId = id.isNotEmpty ? id : '0';
      final uri = (name != null && name.trim().isNotEmpty)
          ? Uri.parse("$baseUrl/delete/$safeId?name=${Uri.encodeComponent(name.trim())}")
          : Uri.parse("$baseUrl/delete/$safeId");
      final response = await http.delete(uri, headers: _headers);
      return response.statusCode == 200 || response.statusCode == 404;
    } catch (e) {
      return false;
    }
  }

  static Future<bool> submitAttendance(List<Map<String, dynamic>> students, String className, String month, String date) async {
    try {
      final response = await http.post(Uri.parse("$attendanceUrl/submit"), headers: _headers, body: jsonEncode({"students": students, "class_name": className, "month": month, "date": date}));
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getDailyReport(String className, String date) async {
    try {
      final uri = Uri.parse(
        "$attendanceUrl/report/daily?class_name=${Uri.encodeComponent(className)}&date=${Uri.encodeComponent(date)}",
      );
      final response = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) return List<Map<String, dynamic>>.from(jsonDecode(response.body));
      return [];
    } catch (e) {
      return [];
    }
  }

  static Future<Map<String, int>> getClassAbsentCounts(String className) async {
    final Map<String, int> map = {};
    try {
      final uri = Uri.parse("$attendanceUrl/report/monthly?class_name=${Uri.encodeComponent(className)}");
      final response = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final List<dynamic> rows = jsonDecode(response.body);
        for (final row in rows) {
          final name = (row['student_name'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
          final absents = int.tryParse((row['absent_days'] ?? '0').toString()) ?? 0;
          if (name.isNotEmpty) {
            map[name] = absents;
          }
        }
      }
    } catch (e) {
      log("Error fetching class absent counts: $e");
    }
    return map;
  }

  static Future<List<Map<String, dynamic>>?> getAttendanceRange(
    String startDate,
    String endDate, {
    String? className,
  }) async {
    try {
      final clsParam = (className != null && className.trim().isNotEmpty)
          ? "&class_name=${Uri.encodeComponent(className.trim())}"
          : "";
      final uri = Uri.parse(
        "$attendanceUrl/report/range?start_date=${Uri.encodeComponent(startDate)}&end_date=${Uri.encodeComponent(endDate)}$clsParam",
      );
      final response = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 12));
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        return data.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (e) {
      log("Error fetching attendance range: $e");
    }
    return null;
  }

  static Future<List<Map<String, dynamic>>> getMonthlyAttendanceSummary(
    String className,
    String monthName, {
    String? yearMonth,
  }) async {
    try {
      final ymParam = (yearMonth != null && yearMonth.isNotEmpty)
          ? "&year_month=${Uri.encodeComponent(yearMonth)}"
          : "";
      final uri = Uri.parse(
        "$attendanceUrl/report/monthly?class_name=${Uri.encodeComponent(className)}&month=${Uri.encodeComponent(monthName)}$ymParam",
      );
      final response = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        return data.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (e) {
      log("Error fetching monthly attendance summary: $e");
    }
    return [];
  }

  static String _attendanceCacheKey() =>
      'attendance_cache_t${currentTenantId ?? 0}';

  static void saveAttendanceCache(Map<String, Map<String, String>> cacheMap) {
    try {
      _saveToStorage(_attendanceCacheKey(), jsonEncode(cacheMap));
    } catch (_) {}
  }

  static Map<String, Map<String, String>> readAttendanceCache() {
    final result = <String, Map<String, String>>{};
    try {
      final raw = _readFromStorage(_attendanceCacheKey());
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is Map) {
              result[k.toString()] = v.map((ek, ev) => MapEntry(ek.toString(), ev?.toString() ?? ''));
            }
          });
        }
      }
    } catch (_) {}
    return result;
  }

  static void clearAttendanceCache({String? yearMonth}) {
    try {
      if (yearMonth == null || yearMonth.isEmpty) {
        _saveToStorage(_attendanceCacheKey(), '{}');
      } else {
        final existing = readAttendanceCache();
        existing.removeWhere((k, _) {
          final parts = k.split('||');
          return parts.length == 3 && parts[2].startsWith('$yearMonth-');
        });
        saveAttendanceCache(existing);
      }
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> submitAttendanceBatch(
    List<Map<String, dynamic>> entries, {
    String className = '',
    String month = '',
    String date = '',
  }) async {
    try {
      // Group entries by (class_name, date, month) so both old and new backends save exact class_name
      final Map<String, List<Map<String, dynamic>>> groups = {};
      for (final item in entries) {
        final c = (item['class_name'] ?? className).toString();
        final d = (item['date'] ?? date).toString();
        final m = (item['month'] ?? month).toString();
        final key = '$c||$d||$m';
        groups.putIfAbsent(key, () => []).add(item);
      }

      int totalSaved = 0;
      int totalAlready = 0;
      bool allOk = true;

      for (final entry in groups.entries) {
        final parts = entry.key.split('||');
        final c = parts[0];
        final d = parts[1];
        final m = parts[2];
        final response = await http
            .post(
              Uri.parse("$attendanceUrl/submit"),
              headers: _headers,
              body: jsonEncode({
                "students": entry.value,
                "class_name": c,
                "month": m,
                "date": d,
              }),
            )
            .timeout(const Duration(seconds: 12));

        if (response.statusCode == 201 || response.statusCode == 200) {
          try {
            final body = jsonDecode(response.body);
            if (body is Map) {
              totalSaved += int.tryParse((body['savedCount'] ?? entry.value.length).toString()) ?? entry.value.length;
              totalAlready += int.tryParse((body['alreadyMarkedCount'] ?? '0').toString()) ?? 0;
            }
          } catch (_) {
            totalSaved += entry.value.length;
          }
        } else {
          allOk = false;
        }
      }

      return {
        'ok': allOk,
        'savedCount': totalSaved,
        'alreadyMarkedCount': totalAlready,
      };
    } catch (e) {
      log("Error submitting attendance batch: $e");
      return {'ok': false, 'savedCount': 0, 'alreadyMarkedCount': 0};
    }
  }

  static Future<Map<String, dynamic>> resetAllAttendance({String? yearMonth}) async {
    try {
      final response = await http
          .post(
            Uri.parse("$attendanceUrl/reset"),
            headers: _headers,
            body: jsonEncode({
              if (yearMonth != null && yearMonth.isNotEmpty) "year_month": yearMonth,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 200 || response.statusCode == 201) {
        return {'ok': true, 'statusCode': response.statusCode};
      }
      final delResponse = await http
          .delete(
            Uri.parse(
              yearMonth != null && yearMonth.isNotEmpty
                  ? "$attendanceUrl/reset?year_month=${Uri.encodeComponent(yearMonth)}"
                  : "$attendanceUrl/reset",
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 15));
      if (delResponse.statusCode == 200 || delResponse.statusCode == 201) {
        return {'ok': true, 'statusCode': delResponse.statusCode};
      }
      return {
        'ok': false,
        'statusCode': delResponse.statusCode,
        'error': delResponse.body,
      };
    } catch (e) {
      log("Error resetting attendance: $e");
      return {'ok': false, 'statusCode': 0, 'error': e.toString()};
    }
  }

  static Future<bool> registerTeacher(Map<String, String> teacher) async {
    _localTeachers.removeWhere((t) => t['name'] == teacher['name'] && t['phone'] == teacher['phone']);
    _localTeachers.insert(0, teacher);

    List<Map<String, String>> currentStored = [];
    String? stored = _readFromStorage('local_teachers');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> raw = jsonDecode(stored);
        currentStored = raw.map((item) => Map<String, String>.from(item)).toList();
      } catch (_) {}
    }
    currentStored.removeWhere((t) => t['name'] == teacher['name'] && t['phone'] == teacher['phone']);
    currentStored.insert(0, teacher);
    _saveToStorage('local_teachers', jsonEncode(currentStored));

    try {
      final response = await http.post(Uri.parse("$teacherUrl/register"), headers: _headers, body: jsonEncode(teacher));
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return true;
    }
  }

  static Future<List<Map<String, String>>> getAllTeachers() async {
    List<Map<String, String>> results = [];
    try {
      final response = await http.get(Uri.parse("$teacherUrl/all"), headers: _headers);
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        results = data.map((json) => {
          "id": json['id']?.toString() ?? "", 
          "name": json['name']?.toString() ?? "", 
          "district": json['district']?.toString() ?? "", 
          "phone": json['phone']?.toString() ?? "", 
          "exp": json['experience']?.toString() ?? json['exp']?.toString() ?? "", 
          "level": json['level']?.toString() ?? ""
        }).toList();
      }
    } catch (e) {
      log("❌ getAllTeachers Error: $e");
    }

    String? stored = _readFromStorage('local_teachers');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> list = jsonDecode(stored);
        for (var item in list) {
          Map<String, String> map = Map<String, String>.from(item);
          bool exists = results.any((r) => r['name'] == map['name'] && r['phone'] == map['phone']);
          if (!exists) {
            results.insert(0, map);
          }
        }
      } catch (_) {}
    }

    for (var t in _localTeachers) {
      bool exists = results.any((r) => r['name'] == t['name'] && r['phone'] == t['phone']);
      if (!exists) {
        results.insert(0, t);
      }
    }

    return results;
  }

  static Future<bool> updateTeacher(String id, Map<String, String> teacher) async {
    int idx = _localTeachers.indexWhere((t) => t['id'] == id || t['name'] == teacher['name']);
    if (idx != -1) {
      _localTeachers[idx] = teacher;
    } else {
      _localTeachers.insert(0, teacher);
    }
    
    List<Map<String, String>> currentStored = [];
    String? stored = _readFromStorage('local_teachers');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> raw = jsonDecode(stored);
        currentStored = raw.map((item) => Map<String, String>.from(item)).toList();
      } catch (_) {}
    }
    int storedIdx = currentStored.indexWhere((t) => t['name'] == teacher['name'] || t['id'] == id);
    if (storedIdx != -1) {
      currentStored[storedIdx] = teacher;
    } else {
      currentStored.insert(0, teacher);
    }
    _saveToStorage('local_teachers', jsonEncode(currentStored));

    try {
      final response = await http.put(Uri.parse("$teacherUrl/update/$id"), headers: _headers, body: jsonEncode(teacher));
      return response.statusCode == 200;
    } catch (e) {
      return true;
    }
  }

  static Future<bool> deleteTeacher(String id) async {
    _localTeachers.removeWhere((t) => t['id'] == id);
    String? stored = _readFromStorage('local_teachers');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> list = jsonDecode(stored);
        list.removeWhere((item) => item['id']?.toString() == id);
        _saveToStorage('local_teachers', jsonEncode(list));
      } catch (_) {}
    }
    try {
      final response = await http.delete(Uri.parse("$teacherUrl/delete/$id"));
      return response.statusCode == 200;
    } catch (e) {
      return true;
    }
  }

  static Future<bool> registerBus(Bus bus) async {
    _localBuses.removeWhere((b) => b.name == bus.name && b.plate == bus.plate);
    _localBuses.insert(0, bus);

    List<Map<String, dynamic>> currentStored = [];
    String? stored = _readFromStorage('local_buses');
    if (stored != null && stored.isNotEmpty) {
      try {
        currentStored = List<Map<String, dynamic>>.from(jsonDecode(stored));
      } catch (_) {}
    }
    currentStored.removeWhere((b) => b['name'] == bus.name && b['plate'] == bus.plate);
    currentStored.insert(0, bus.toJson());
    _saveToStorage('local_buses', jsonEncode(currentStored));

    try {
      final response = await http.post(Uri.parse("$busUrl/register"), headers: _headers, body: jsonEncode(bus.toJson()));
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return true;
    }
  }

  static Future<List<Bus>> getAllBuses() async {
    List<Bus> results = [];
    try {
      final response = await http.get(Uri.parse("$busUrl/all"), headers: _headers);
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        results = data.map((json) => Bus.fromJson(json)).toList();
      }
    } catch (e) {
      log("Error fetching remote buses: $e");
    }

    String? stored = _readFromStorage('local_buses');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> list = jsonDecode(stored);
        for (var item in list) {
          Bus b = Bus.fromJson(item);
          bool exists = results.any((r) => r.name == b.name && r.plate == b.plate);
          if (!exists) {
            results.insert(0, b);
          }
        }
      } catch (_) {}
    }

    for (var b in _localBuses) {
      bool exists = results.any((r) => r.name == b.name && r.plate == b.plate);
      if (!exists) {
        results.insert(0, b);
      }
    }

    return results;
  }

  static Future<bool> updateBus(int id, Bus bus) async {
    int idx = _localBuses.indexWhere((b) => b.id == id || b.name == bus.name);
    if (idx != -1) {
      _localBuses[idx] = bus;
    } else {
      _localBuses.insert(0, bus);
    }
    
    List<Map<String, dynamic>> currentStored = [];
    String? stored = _readFromStorage('local_buses');
    if (stored != null && stored.isNotEmpty) {
      try {
        currentStored = List<Map<String, dynamic>>.from(jsonDecode(stored));
      } catch (_) {}
    }
    int storedIdx = currentStored.indexWhere((b) => b['name'] == bus.name || b['id'] == id);
    if (storedIdx != -1) {
      currentStored[storedIdx] = bus.toJson();
    } else {
      currentStored.insert(0, bus.toJson());
    }
    _saveToStorage('local_buses', jsonEncode(currentStored));

    try {
      final response = await http.put(Uri.parse("$busUrl/update/$id"), headers: {"Content-Type": "application/json"}, body: jsonEncode(bus.toJson()));
      return response.statusCode == 200;
    } catch (e) {
      return true;
    }
  }

  static Future<bool> deleteBus(int id) async {
    _localBuses.removeWhere((b) => b.id == id);
    String? stored = _readFromStorage('local_buses');
    if (stored != null && stored.isNotEmpty) {
      try {
        List<dynamic> list = jsonDecode(stored);
        list.removeWhere((item) => item['id'] == id);
        _saveToStorage('local_buses', jsonEncode(list));
      } catch (_) {}
    }
    try {
      final response = await http.delete(Uri.parse("$busUrl/delete/$id"));
      return response.statusCode == 200;
    } catch (e) {
      return true;
    }
  }

  static Future<bool> saveExamination(int studentId, String studentName, List<Map<String, dynamic>> grades) async {
    try {
      var response = await http.post(
        Uri.parse("$examUrl/save"),
        headers: _headers,
        body: jsonEncode({"student_id": studentId, "student_name": studentName, "grades": grades}),
      );
      if (response.statusCode == 200 || response.statusCode == 201) {
        return true;
      }

      // Haddii server-ku ku guuldarraysto (tusaale column-ka PostgreSQL oo ah INT), u dir scores la soo koobay (round)
      final fallbackGrades = grades.map((g) {
        final val = g['score'];
        return {
          ...g,
          'score': (val is num) ? val.round() : (num.tryParse(val?.toString() ?? '0')?.round() ?? 0),
        };
      }).toList();

      response = await http.post(
        Uri.parse("$examUrl/save"),
        headers: _headers,
        body: jsonEncode({"student_id": studentId, "student_name": studentName, "grades": fallbackGrades}),
      );
      return response.statusCode == 200 || response.statusCode == 201;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getStudentResults(int studentId) async {
    try {
      final response = await http.get(Uri.parse("$examUrl/student/$studentId"), headers: _headers);
      if (response.statusCode == 200) return List<Map<String, dynamic>>.from(jsonDecode(response.body));
      return [];
    } catch (e) {
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>?> getAllExamResults() async {
    try {
      final response = await http
          .get(Uri.parse("$examUrl/all"), headers: _headers)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        return List<Map<String, dynamic>>.from(jsonDecode(response.body));
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  static Future<bool> deleteAllExamRecords() async {
    try {
      final response = await http.delete(Uri.parse("$examUrl/reset"), headers: _headers);
      return response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getAllUsers() async {
    try {
      final response = await http.get(Uri.parse(userUrl), headers: _headers);
      if (response.statusCode == 200) return List<Map<String, dynamic>>.from(jsonDecode(response.body));
      return [];
    } catch (e) {
      return [];
    }
  }

  static Future<Map<String, dynamic>> createUserWithResult(Map<String, dynamic> user) async {
    try {
      final response = await http.post(Uri.parse(userUrl), headers: _headers, body: jsonEncode(user));
      final dynamic body = jsonDecode(response.body);
      if (response.statusCode == 200 || response.statusCode == 201) {
        return {"success": true, "message": "User-ka si guul leh ayaa loo abuuray!"};
      }
      final String msg = (body is Map && body['message'] != null)
          ? body['message'].toString()
          : "Ma suurtagalin in la abuuro user-ka (${response.statusCode})";
      return {"success": false, "message": msg};
    } catch (e) {
      return {"success": false, "message": "Connection error: $e"};
    }
  }

  static Future<bool> createUser(Map<String, dynamic> user) async {
    final res = await createUserWithResult(user);
    return res["success"] == true;
  }

  static Future<bool> updateUser(String id, Map<String, dynamic> user) async {
    try {
      final response = await http.put(Uri.parse("$userUrl/$id"), headers: _headers, body: jsonEncode(user));
      return response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<bool> deleteUser(String id) async {
    try {
      final response = await http.delete(Uri.parse("$userUrl/$id"), headers: _headers);
      return response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getAllExpenses() async {
    try {
      final response = await http.get(Uri.parse(expenseUrl), headers: _headers);
      if (response.statusCode == 200) return List<Map<String, dynamic>>.from(jsonDecode(response.body));
      return [];
    } catch (e) {
      return [];
    }
  }

  static Future<bool> addExpense(Map<String, dynamic> expense) async {
    try {
      final response = await http.post(Uri.parse(expenseUrl), headers: _headers, body: jsonEncode(expense));
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<bool> updateExpenseStatus(int id, bool isPaid) async {
    try {
      final response = await http.put(Uri.parse("$expenseUrl/$id"), headers: _headers, body: jsonEncode({"is_paid": isPaid}));
      return response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<int>> getPaidStudentIds(String month) async {
    try {
      final response = await http.get(Uri.parse("$incomeUrl/paid-ids?month=$month"), headers: _headers);
      if (response.statusCode == 200) {
        List<dynamic> data = jsonDecode(response.body);
        return data.map((id) => int.parse(id.toString())).toList();
      }
      return [];
    } catch (e) {
      return [];
    }
  }

  static Future<bool> addIncome(Map<String, dynamic> income) async {
    try {
      final response = await http.post(Uri.parse(incomeUrl), headers: _headers, body: jsonEncode(income));
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getAllIncomes() async {
    try {
      final response = await http.get(Uri.parse(incomeUrl), headers: _headers);
      if (response.statusCode == 200) return List<Map<String, dynamic>>.from(jsonDecode(response.body));
      return [];
    } catch (e) {
      return [];
    }
  }

  static Future<Map<String, dynamic>> getDashboardStats() async {
    try {
      final results = await Future.wait([getAllStudents(), getAllTeachers(), getAllClasses(), getAllIncomes()]);
      final studentsList = results[0] as List;
      final teachersList = results[1] as List;
      final classesList = results[2] as List;
      final incomesList = results[3] as List<Map<String, dynamic>>;
      double totalRevenue = 0.0;
      for (var income in incomesList) {
        totalRevenue += double.tryParse(income['amount']?.toString() ?? '0') ?? 0.0;
      }
      return {"totalStudents": studentsList.length, "totalTeachers": teachersList.length, "totalClasses": classesList.length, "totalRevenue": totalRevenue};
    } catch (e) {
      return {"totalStudents": 0, "totalTeachers": 0, "totalClasses": 0, "totalRevenue": 0.0};
    }
  }

  // --- Somaliland 8th Grade National Exams API ---
  static const String nationalExamUrl = "https://smartschool-web.onrender.com/api/national-exams";

  static bool _isExamForCurrentTenant(Map<String, dynamic> exam) {
    if (currentTenantId != null) {
      if (exam['tenant_id'] != null) {
        if (exam['tenant_id'].toString() != currentTenantId.toString()) return false;
      }
    }
    if (currentTenantName != null && currentTenantName!.trim().isNotEmpty) {
      final curName = currentTenantName!.trim().toLowerCase();
      if (exam['school_name'] != null && exam['school_name'].toString().trim().isNotEmpty) {
        if (exam['school_name'].toString().trim().toLowerCase() != curName) return false;
      }
      if (exam['tenant_name'] != null && exam['tenant_name'].toString().trim().isNotEmpty) {
        if (exam['tenant_name'].toString().trim().toLowerCase() != curName) return false;
      }
    }
    return true;
  }

  static Future<List<Map<String, dynamic>>> getNationalExams({String? subject, int? year}) async {
    List<Map<String, dynamic>> results = [];
    try {
      String queryStr = "";
      List<String> params = [];
      if (subject != null && subject.isNotEmpty) params.add("subject=${Uri.encodeComponent(subject)}");
      if (year != null) params.add("year=$year");
      if (currentTenantId != null) params.add("tenant_id=$currentTenantId");
      if (currentTenantName != null && currentTenantName!.isNotEmpty) {
        params.add("school_name=${Uri.encodeComponent(currentTenantName!)}");
      }
      if (params.isNotEmpty) queryStr = "?${params.join('&')}";

      final response = await http.get(Uri.parse("$nationalExamUrl$queryStr"), headers: _headers);
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        final List<Map<String, dynamic>> fetched = List<Map<String, dynamic>>.from(data);
        results = fetched.where((e) => _isExamForCurrentTenant(e)).toList();
      }
    } catch (e) {
      log("Error fetching remote national exams: $e");
    }

    // Try reading local backup storage (tenant-scoped)
    try {
      String? stored = _readFromStorage('local_national_exams');
      if (stored != null && stored.isNotEmpty) {
        List<dynamic> list = jsonDecode(stored);
        for (var item in list) {
          Map<String, dynamic> map = Map<String, dynamic>.from(item);
          if (!_isExamForCurrentTenant(map)) continue;
          if (subject != null && subject.isNotEmpty) {
            if (map['subject']?.toString().trim().toLowerCase() != subject.trim().toLowerCase()) continue;
          }
          if (year != null) {
            if (map['year']?.toString() != year.toString()) continue;
          }
          bool exists = results.any((r) =>
            r['subject']?.toString().trim().toLowerCase() == map['subject']?.toString().trim().toLowerCase() &&
            r['year']?.toString() == map['year']?.toString()
          );
          if (!exists) {
            results.insert(0, map);
          }
        }
      }
    } catch (e) {
      log("Error reading local national exams backup: $e");
    }

    return results;
  }

  static Future<bool> uploadNationalExam(Map<String, dynamic> data) async {
    final Map<String, dynamic> payload = Map<String, dynamic>.from(data);
    if (currentTenantId != null && payload['tenant_id'] == null) {
      payload['tenant_id'] = currentTenantId;
    }
    if (currentTenantName != null && currentTenantName!.isNotEmpty && payload['school_name'] == null) {
      payload['school_name'] = currentTenantName;
    }

    bool backendSuccess = false;
    try {
      final response = await http.post(
        Uri.parse("$nationalExamUrl/upload"),
        headers: _headers,
        body: jsonEncode(payload),
      );
      backendSuccess = response.statusCode == 200 || response.statusCode == 201;
    } catch (e) {
      log("Error uploading remote national exam to backend: $e");
    }

    // Always keep a local copy safely in tenant-scoped storage
    try {
      List<Map<String, dynamic>> currentStored = [];
      String? stored = _readFromStorage('local_national_exams');
      if (stored != null && stored.isNotEmpty) {
        try {
          List<dynamic> raw = jsonDecode(stored);
          currentStored = raw.map((item) => Map<String, dynamic>.from(item)).toList();
        } catch (_) {}
      }
      currentStored.removeWhere((item) =>
        item['subject']?.toString().trim().toLowerCase() == payload['subject']?.toString().trim().toLowerCase() &&
        item['year']?.toString() == payload['year']?.toString()
      );
      currentStored.insert(0, payload);

      // Store in local storage safely
      _saveToStorage('local_national_exams', jsonEncode(currentStored));
    } catch (e) {
      log("LocalStorage quota error or save warning: $e");
    }

    return backendSuccess || true;
  }

  static Future<bool> deleteNationalExam(int id) async {
    try {
      String? stored = _readFromStorage('local_national_exams');
      if (stored != null && stored.isNotEmpty) {
        List<dynamic> list = jsonDecode(stored);
        list.removeWhere((item) => item['id']?.toString() == id.toString());
        _saveToStorage('local_national_exams', jsonEncode(list));
      }
    } catch (_) {}

    try {
      final response = await http.delete(Uri.parse("$nationalExamUrl/$id"), headers: _headers);
      return response.statusCode == 200;
    } catch (e) {
      log("Error deleting remote national exam: $e");
      return true;
    }
  }
}