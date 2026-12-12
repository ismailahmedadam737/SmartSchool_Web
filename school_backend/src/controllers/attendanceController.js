const AttendanceModel = require('../models/Attendance');

const getTenantId = (req) => {
    const tid = req.tenantId || req.headers['x-tenant-id'] || req.query.tenant_id || req.body.tenant_id;
    return tid ? parseInt(tid, 10) : null;
};

// Xareynta Liiska Attendance-ka
exports.submitAttendance = async (req, res) => {
  try {
    const { students, class_name, month, date } = req.body;
    const tenantId = getTenantId(req);

    // Waxaan isticmaalaynaa Map si aan u fulino dhamaan INSERT/UPDATE/DELETE isku mar
    const promises = (students || []).map(student => {
      const targetClass = student.class_name || student.className || class_name;
      const targetDate = student.date || date;
      const targetMonth = student.month || month;
      if (student.clear === true || student.isPresent === null || student.isPresent === undefined) {
        return AttendanceModel.deleteAttendance(student.name, targetClass, targetDate, tenantId);
      }
      return AttendanceModel.saveAttendance({
        student_name: student.name,
        class_name: targetClass,
        status: student.isPresent ? 'Present' : 'Absent',
        remarks: student.remarks || '',
        month: targetMonth,
        date: targetDate
      }, tenantId);
    });

    const results = await Promise.all(promises);
    const alreadyMarkedCount = results.filter(r => r && r.alreadyMarked).length;
    const savedCount = results.filter(r => r && r.saved).length;

    res.status(201).json({
      message: alreadyMarkedCount > 0 && savedCount === 0
        ? "Waa la xaadiriyey!"
        : "Attendance processed successfully!",
      savedCount,
      alreadyMarkedCount,
      alreadyMarked: alreadyMarkedCount > 0 && savedCount === 0,
    });
  } catch (error) {
    console.error("Submission Error:", error);
    res.status(500).json({ error: error.message });
  }
};

// Soo qaadista History-ga Maalinta
exports.getDailyReport = async (req, res) => {
  try {
    const { class_name, date } = req.query;
    const tenantId = getTenantId(req);
    const report = await AttendanceModel.getAttendanceByDate(class_name, date, tenantId);
    res.status(200).json(report);
  } catch (error) {
    res.status(500).json({ error: error.message });
  }
};

// Soo qaadista Warbixinta Bisha (30 Days)
exports.getSummary = async (req, res) => {
  try {
    const { class_name, month, year_month } = req.query;
    const tenantId = getTenantId(req);
    const summary = await AttendanceModel.getMonthlySummary(class_name, month, tenantId, year_month);
    res.status(200).json(summary);
  } catch (error) {
    res.status(500).json({ error: error.message });
  }
};

// Soo qaadista xogta u dhexeysa laba taariikh (Todobaad / Bil)
exports.getRangeReport = async (req, res) => {
  try {
    const { start_date, end_date, class_name } = req.query;
    if (!start_date || !end_date) {
      return res.status(400).json({ error: "start_date and end_date are required" });
    }
    const tenantId = getTenantId(req);
    const rows = await AttendanceModel.getAttendanceByRange(start_date, end_date, class_name, tenantId);
    res.status(200).json(rows);
  } catch (error) {
    res.status(500).json({ error: error.message });
  }
};

// All Reset dhammaan fasallada (dhammaadka bisha ama reset guud)
exports.resetAllAttendance = async (req, res) => {
  try {
    const tenantId = getTenantId(req);
    const yearMonth = (req.body && req.body.year_month) || req.query.year_month || null;
    const result = await AttendanceModel.resetAllAttendance(tenantId, yearMonth);
    res.status(200).json({
      message: "Dhammaan fasallada xaadiriskooda waa la reset gareeyey!",
      deletedCount: result.deletedCount,
    });
  } catch (error) {
    res.status(500).json({ error: error.message });
  }
};