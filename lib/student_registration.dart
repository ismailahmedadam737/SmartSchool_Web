import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:iftiinshe/Service/api_service.dart';
import 'package:iftiinshe/models/student_model.dart';

class StudentRegistrationPage extends StatefulWidget {
  const StudentRegistrationPage({super.key});

  @override
  State<StudentRegistrationPage> createState() => _RegistrationScreenState();
}

class _RegistrationScreenState extends State<StudentRegistrationPage> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _districtController = TextEditingController();
  final TextEditingController _neighborController = TextEditingController();
  final TextEditingController _searchStudentController = TextEditingController();
  
  final ScrollController _classScrollController = ScrollController();

  List<String> _classes = [];
  String? _selectedClass; 
  String? _viewingClass;   
  List<Map<String, String>> students = [];
  bool _isSyncing = false;
  bool _sortAZ = false;

  @override
  void initState() {
    super.initState();
    _loadSyncLocalStudents();
    _loadDataFromDatabase(); 
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _districtController.dispose();
    _neighborController.dispose();
    _searchStudentController.dispose();
    _classScrollController.dispose();
    super.dispose();
  }

  void _loadSyncLocalStudents() {
    final String? stored = ApiService.readStorage('local_students');
    if (stored != null && stored.isNotEmpty) {
      try {
        final List<dynamic> list = jsonDecode(stored);
        final List<Map<String, String>> loaded = list.map((s) => {
          "id": s['id']?.toString() ?? '',
          "name": s['name']?.toString() ?? '',
          "phone": s['phone']?.toString() ?? '',
          "district": s['district']?.toString() ?? '',
          "neighbor": s['neighbor']?.toString() ?? '',
          "class": s['class']?.toString() ?? s['className']?.toString() ?? '',
        }).toList();

        if (loaded.isNotEmpty) {
          students = loaded;
          _classes = students
              .map((s) => s['class'] ?? '')
              .where((c) => c.isNotEmpty)
              .toSet()
              .toList();
          _classes.sort();
          if (_classes.isNotEmpty && _viewingClass == null) {
            _viewingClass = _classes.first;
          }
        }
      } catch (_) {}
    }
  }

  Future<void> _loadDataFromDatabase() async {
    setState(() => _isSyncing = true);
    try {
      final List<StudentModel> fetched = await ApiService.getAllStudents(limit: 1000);
      setState(() {
        List<Map<String, String>> newFetched = fetched.map((s) => {
          "id": s.idString,
          "name": s.name,
          "phone": s.phone,
          "district": s.district,
          "neighbor": s.neighbor,
          "class": s.className,
        }).toList();

        // Server-ka ayaa ah ilaha rasmiga ah si aanay magacyadii hore ee la beddelay dib ugu soo laaban
        students = newFetched;

        _classes = students
            .map((s) => s['class'] ?? '')
            .where((c) => c.isNotEmpty)
            .toSet()
            .toList();
        
        _classes.sort(); 

        if (_classes.isNotEmpty && (_viewingClass == null || !_classes.contains(_viewingClass))) {
          _viewingClass = _classes.first;
        }
      });
    } catch (e) {
      debugPrint("Error loading students: $e");
    } finally {
      setState(() => _isSyncing = false);
    }
  }

  String? _editingStudentId;
  String? _editingOriginalName;
  String? _editingOriginalPhone;

  void _addNewClassDialog() {
    TextEditingController classController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Add New Class"),
        content: TextField(
          controller: classController,
          decoration: const InputDecoration(hintText: "Tusaale: 9A, 10B..."),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text("Ka noqo")),
          ElevatedButton(
            onPressed: () {
              if (classController.text.isNotEmpty) {
                setState(() {
                  String newClass = classController.text.toUpperCase();
                  if (!_classes.contains(newClass)) _classes.add(newClass);
                  _selectedClass = newClass;
                });
                Navigator.pop(context);
              }
            },
            child: const Text("Ku dar"),
          ),
        ],
      ),
    );
  }

  void _saveStudent() async {
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();
    final district = _districtController.text.trim();
    final neighbor = _neighborController.text.trim();

    if (name.isEmpty || phone.isEmpty || _selectedClass == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Fadlan buuxi Magaca, Taleefanka iyo Fasalka!"),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    bool isEditing = (_editingStudentId != null && _editingStudentId!.isNotEmpty) ||
                     (_editingOriginalName != null && _editingOriginalName!.isNotEmpty);
    debugPrint("🔍 _saveStudent called | isEditing: $isEditing | editingStudentId: $_editingStudentId | oldName: $_editingOriginalName");

    final String normNewName = name.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
    final bool isDuplicateName = students.any((s) {
      final existingName = (s['name'] ?? '').toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
      if (existingName != normNewName) return false;
      if (isEditing) {
        final sId = s['id'] ?? '';
        if (_editingStudentId != null && _editingStudentId!.isNotEmpty && sId == _editingStudentId) {
          return false;
        }
        if (_editingOriginalName != null &&
            _editingOriginalName!.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim() == existingName) {
          return false;
        }
      }
      return true;
    });

    if (isDuplicateName) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("⚠️ Ardeygani wuu diwaangashanyahay!"),
          backgroundColor: Colors.red,
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }

    String currentId = _editingStudentId ?? '';
    if (isEditing && (currentId.isEmpty || currentId == 'null')) {
      final match = students.firstWhere(
        (s) => s['name'] == _editingOriginalName && (s['id']?.isNotEmpty ?? false),
        orElse: () => <String, String>{},
      );
      if (match.isNotEmpty && match['id'] != null) {
        currentId = match['id']!;
        _editingStudentId = currentId;
      }
    }

    String newId = isEditing ? currentId : DateTime.now().millisecondsSinceEpoch.toString();
    Map<String, String> newStudentMap = {
      "id": newId,
      "name": name,
      "phone": phone,
      "district": district,
      "neighbor": neighbor,
      "class": _selectedClass!,
    };

    String targetClass = _selectedClass!;

    setState(() {
      _viewingClass = targetClass;
      if (!_classes.contains(targetClass)) {
        _classes.add(targetClass);
        _classes.sort();
      }
      if (!isEditing) {
        students.insert(0, newStudentMap);
      } else {
        int idx = students.indexWhere((s) =>
          (currentId.isNotEmpty && s['id'] == currentId) ||
          (s['name'] == _editingOriginalName)
        );
        if (idx != -1) {
          students[idx] = newStudentMap;
        } else {
          students.insert(0, newStudentMap);
        }
      }
    });

    StudentModel studentObj = StudentModel(
      id: isEditing ? int.tryParse(currentId) : null,
      stringId: isEditing ? currentId : null,
      name: name,
      phone: phone,
      district: district,
      neighbor: neighbor,
      className: targetClass,
      fullName: name,
    );

    bool success = false;
    String? oldNameToUpdate = _editingOriginalName;
    if (isEditing) {
      success = await ApiService.updateStudent(currentId, studentObj, oldName: oldNameToUpdate);
    } else {
      success = await ApiService.registerStudent(studentObj);
    }

    if (!mounted) return;

    _clearFields();
    if (success) {
      await _loadDataFromDatabase(); 
      if (!mounted) return;
      setState(() {
        _viewingClass = targetClass;
      });
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(isEditing ? "✅ Ardayga si guul leh ayaa loo cusboonaysiiyey!" : "✅ Ardayga cusub si guul leh ayaa loo diiwaangeliyey!"),
        backgroundColor: Colors.green,
      ),
    );
  }

  void _deleteStudentFromDb(String id, {String? name}) async {
    final normName = name?.trim().toLowerCase();
    setState(() {
      _isSyncing = true;
      students.removeWhere((s) =>
          (id.isNotEmpty && s['id'] == id) ||
          (normName != null && normName.isNotEmpty && (s['name'] ?? '').trim().toLowerCase() == normName));
    });
    bool isDeleted = await ApiService.deleteStudent(id, name: name);
    if (!mounted) return;
    if (isDeleted) {
      await _loadDataFromDatabase();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("✅ Ardayga waa la tirtiray"), backgroundColor: Colors.green),
      );
    } else {
      await _loadDataFromDatabase();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("❌ Tirtirku ma suurtagalin!"), backgroundColor: Colors.red),
      );
    }
    setState(() => _isSyncing = false);
  }

  void _clearFields() {
    _nameController.clear();
    _phoneController.clear();
    _districtController.clear();
    _neighborController.clear();
    _selectedClass = null;
    _editingStudentId = null;
    _editingOriginalName = null;
    _editingOriginalPhone = null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final bool isDesktop = constraints.maxWidth >= 800;

          if (isDesktop) {
            return Row(
              children: [
                Expanded(
                  flex: 4,
                  child: _buildFormCard(),
                ),
                Expanded(
                  flex: 8,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: _buildStudentSection(isDesktop: true),
                  ),
                ),
              ],
            );
          } else {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  _buildFormCard(),
                  const SizedBox(height: 16),
                  _buildStudentSection(isDesktop: false),
                ],
              ),
            );
          }
        },
      ),
    );
  }

  Widget _buildFormCard() {
    return Container(
      margin: const EdgeInsets.all(8),
      padding: const EdgeInsets.all(25),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 20)],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_editingStudentId != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                margin: const EdgeInsets.only(bottom: 15),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  border: Border.all(color: Colors.amber.shade400),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.edit, color: Colors.orange, size: 20),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        "Habka Wax-ka-bedelka (Edit Mode)",
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.deepOrange),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18, color: Colors.red),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () => setState(() => _clearFields()),
                      tooltip: "Ka noqo Edit",
                    ),
                  ],
                ),
              ),
            ],
            Text(
              _editingStudentId != null ? "Cusboonaysii Ardayga" : "Add New Student", 
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Color(0xFF1A237E)),
            ),
            const SizedBox(height: 25),
            _buildClassDropdown(),
            const SizedBox(height: 15),
            _buildInputField("Magaca Buuxa", Icons.person_outline, _nameController),
            _buildInputField("Taleefanka", Icons.phone_android_outlined, _phoneController),
            _buildInputField("Degmada", Icons.map_outlined, _districtController),
            _buildInputField("Xaafadda", Icons.home_work_outlined, _neighborController),
            const SizedBox(height: 30),
            _isSyncing 
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  ElevatedButton(
                    onPressed: _saveStudent,
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.all(0), 
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                    ),
                    child: Ink(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: _editingStudentId == null 
                              ? [const Color(0xFF6A11CB), const Color(0xFF2575FC)]
                              : [Colors.orange.shade700, Colors.deepOrange.shade600],
                        ),
                        borderRadius: BorderRadius.circular(15),
                      ),
                      child: Container(
                        height: 55,
                        alignment: Alignment.center,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(_editingStudentId == null ? Icons.save : Icons.check_circle_outline, color: Colors.white),
                            const SizedBox(width: 8),
                            Text(
                              _editingStudentId == null ? "Kaydi Xogta" : "Cusboonaysii Xogta", 
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_editingStudentId != null) ...[
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _clearFields()),
                      icon: const Icon(Icons.cancel_outlined, color: Colors.red),
                      label: const Text("Ka noqo Edit-ka", style: TextStyle(color: Colors.red)),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Colors.red),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                        minimumSize: const Size.fromHeight(45),
                      ),
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStudentSection({required bool isDesktop}) {
    final listWidget = Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
      child: _isSyncing 
        ? const Center(child: CircularProgressIndicator())
        : _viewingClass == null 
          ? const Center(child: Padding(
              padding: EdgeInsets.all(20.0),
              child: Text("Fadlan doorto mid ka mid ah fasallada kore"),
            ))
          : _buildFilteredStudentList(),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 10,
          children: [
            const Text(
              "Dooro Fasal si aad u aragto Ardayda", 
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF1A237E)),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Searching ardayda (Top Right - ku ag yaal + Button)
                SizedBox(
                  width: isDesktop ? 250 : 170,
                  height: 40,
                  child: TextField(
                    controller: _searchStudentController,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: "Raadi arday...",
                      hintStyle: const TextStyle(fontSize: 13, color: Colors.grey),
                      prefixIcon: const Icon(Icons.search, size: 18, color: Color(0xFF6A11CB)),
                      suffixIcon: _searchStudentController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 16, color: Colors.grey),
                              onPressed: () {
                                _searchStudentController.clear();
                                setState(() {});
                              },
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFF6A11CB), width: 1.5),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: _sortAZ ? "Kala horreysii A-Z (Shidan)" : "U habeey A-Z",
                  child: InkWell(
                    onTap: () => setState(() => _sortAZ = !_sortAZ),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: _sortAZ ? const Color(0xFF6A11CB) : Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: _sortAZ ? const Color(0xFF6A11CB) : Colors.grey.shade300),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.sort_by_alpha, size: 16, color: _sortAZ ? Colors.white : const Color(0xFF6A11CB)),
                          const SizedBox(width: 4),
                          Text(
                            "A-Z",
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _sortAZ ? Colors.white : const Color(0xFF6A11CB),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _addNewClassDialog, 
                  icon: const Icon(Icons.add),
                  style: IconButton.styleFrom(backgroundColor: const Color(0xFF6A11CB)),
                  tooltip: "Add New Class",
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 15),
        
        Listener(
          onPointerSignal: (pointerSignal) {
            if (pointerSignal is PointerScrollEvent) {
              final newOffset = _classScrollController.offset + pointerSignal.scrollDelta.dy;
              _classScrollController.jumpTo(newOffset.clamp(0.0, _classScrollController.position.maxScrollExtent));
            }
          },
          child: RawScrollbar(
            controller: _classScrollController,
            thumbVisibility: true,
            thickness: 6,
            radius: const Radius.circular(10),
            thumbColor: const Color(0xFF6A11CB).withOpacity(0.3),
            child: Container(
              height: 110,
              padding: const EdgeInsets.only(bottom: 15),
              child: ListView.builder(
                controller: _classScrollController,
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                itemCount: _classes.length,
                itemBuilder: (context, index) {
                  bool isSelected = _viewingClass == _classes[index];
                  return GestureDetector(
                    onTap: () => setState(() => _viewingClass = _classes[index]),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      width: 100,
                      margin: const EdgeInsets.only(right: 12, top: 4, bottom: 4),
                      decoration: BoxDecoration(
                        gradient: isSelected ? const LinearGradient(colors: [Color(0xFF6A11CB), Color(0xFF2575FC)]) : null,
                        color: isSelected ? null : Colors.white,
                        borderRadius: BorderRadius.circular(18),
                        boxShadow: [
                          if (isSelected) BoxShadow(color: const Color(0xFF6A11CB).withOpacity(0.3), blurRadius: 10, offset: const Offset(0, 4))
                          else BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 5)
                        ],
                        border: Border.all(color: isSelected ? Colors.transparent : Colors.grey.shade200),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.school, color: isSelected ? Colors.white : Colors.blueGrey, size: 24),
                          const SizedBox(height: 6),
                          Text(_classes[index], 
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: isSelected ? Colors.white : Colors.black87)),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),

        const SizedBox(height: 15),

        if (isDesktop)
          Expanded(child: listWidget)
        else
          SizedBox(height: 400, child: listWidget),
      ],
    );
  }

  Widget _buildFilteredStudentList() {
    final query = _searchStudentController.text.trim().toLowerCase();
    final List<Map<String, String>> filteredList;

    if (query.isEmpty) {
      filteredList = students.where((s) => s['class'] == _viewingClass).toList();
    } else {
      final inClass = students.where((s) =>
        s['class'] == _viewingClass &&
        ((s['name'] ?? '').toLowerCase().contains(query) ||
         (s['phone'] ?? '').toLowerCase().contains(query) ||
         (s['district'] ?? '').toLowerCase().contains(query) ||
         (s['neighbor'] ?? '').toLowerCase().contains(query))
      ).toList();

      if (inClass.isNotEmpty) {
        filteredList = inClass;
      } else {
        filteredList = students.where((s) =>
          (s['name'] ?? '').toLowerCase().contains(query) ||
          (s['phone'] ?? '').toLowerCase().contains(query) ||
          (s['class'] ?? '').toLowerCase().contains(query) ||
          (s['district'] ?? '').toLowerCase().contains(query) ||
          (s['neighbor'] ?? '').toLowerCase().contains(query)
        ).toList();
      }
    }

    if (_sortAZ) {
      filteredList.sort((a, b) => (a['name'] ?? '').trim().toLowerCase().compareTo((b['name'] ?? '').trim().toLowerCase()));
    }

    if (filteredList.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20.0),
          child: Text(
            query.isNotEmpty ? "Lama helin arday u dhigma '$query'" : "Fasalkan arday kuma jirto",
            style: const TextStyle(color: Colors.grey, fontSize: 15),
          ),
        ),
      );
    }

    return ListView.builder(
      itemCount: filteredList.length,
      itemBuilder: (context, index) {
        final student = filteredList[index];
        return Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15), side: BorderSide(color: Colors.grey.shade100)),
          child: ListTile(
            onTap: () => _showStudentDetails(student),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 28,
                  child: Text(
                    "${index + 1}.",
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF6A11CB)),
                  ),
                ),
                CircleAvatar(
                  backgroundColor: const Color(0xFF6A11CB).withOpacity(0.1),
                  child: Text(
                    (student['name'] != null && student['name']!.isNotEmpty) ? student['name']![0] : '?',
                    style: const TextStyle(color: Color(0xFF6A11CB), fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            title: Text(student['name']!, style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text(
              query.isNotEmpty && filteredList.any((s) => s['class'] != _viewingClass)
                  ? "${student['phone']!} • Fasal: ${student['class'] ?? ''}"
                  : student['phone']!,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(icon: const Icon(Icons.edit_outlined, color: Colors.blue), onPressed: () => _startUpdate(student)),
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red), 
                  onPressed: () {
                    _deleteStudentFromDb(student['id'] ?? '', name: student['name']);
                  }
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _startUpdate(Map<String, String> student) {
    setState(() {
      _editingStudentId = student['id'];
      _editingOriginalName = student['name'];
      _editingOriginalPhone = student['phone'];
      _nameController.text = student['name'] ?? '';
      _phoneController.text = student['phone'] ?? '';
      _districtController.text = student['district'] ?? '';
      _neighborController.text = student['neighbor'] ?? '';
      
      String? cls = student['class'];
      if (cls != null && cls.isNotEmpty) {
        if (!_classes.contains(cls)) {
          _classes.add(cls);
        }
        _selectedClass = cls;
        _viewingClass = cls;
      }
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text("Waxaad wax ka bedelaysaa: ${student['name']}"),
        duration: const Duration(seconds: 2),
        backgroundColor: Colors.blueAccent,
      ),
    );
  }

  void _showStudentDetails(Map<String, String> student) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Center(child: Text(student['name'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold))),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(),
            _detailRow("Fasalka:", student['class'] ?? '-'),
            _detailRow("Taleefanka:", student['phone'] ?? '-'),
            _detailRow("Degmada:", student['district'] ?? '-'),
            _detailRow("Xaafadda:", student['neighbor'] ?? '-'),
            const Divider(),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _startUpdate(student);
            },
            icon: const Icon(Icons.edit, color: Colors.blue),
            label: const Text("Wax ka bedel (Edit)", style: TextStyle(color: Colors.blue, fontWeight: FontWeight.bold)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Xidh", style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.grey)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  Widget _buildClassDropdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15),
      decoration: BoxDecoration(color: Colors.grey[50], borderRadius: BorderRadius.circular(15), border: Border.all(color: Colors.grey.shade300)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _selectedClass,
          hint: Text(_classes.isEmpty ? "Fasallo ma jiraan" : "Xulo Fasalka"),
          isExpanded: true,
          items: _classes.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
          onChanged: (val) => setState(() => _selectedClass = val),
        ),
      ),
    );
  }

  Widget _buildInputField(String label, IconData icon, TextEditingController controller) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: TextField(
        controller: controller,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon, color: const Color(0xFF6A11CB)),
          filled: true,
          fillColor: Colors.grey[50],
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: BorderSide.none),
        ),
      ),
    );
  }
}