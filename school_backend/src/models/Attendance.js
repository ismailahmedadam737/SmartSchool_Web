const pool = require('../config/db');
const { ensureTenantColumn } = require('../utils/tenantIsolation');

let _attendanceSchemaReady = false;
async function ensureAttendanceSchemaOnce() {
  if (_attendanceSchemaReady) return;
  await ensureTenantColumn('attendance').catch(() => {});
  _attendanceSchemaReady = true;
}

class AttendanceModel {
  // 1. Kaydinta ama Cusboonaysiinta (Save or Update) (tenant-scoped)
  static async saveAttendance(data, tenantId) {
    await ensureAttendanceSchemaOnce();
    const { student_name, class_name, status, remarks, month, date } = data;
    
    let query, values;
    if (tenantId) {
      query = `
        INSERT INTO attendance (student_name, class_name, status, remarks, month_name, attendance_date, tenant_id)
        VALUES ($1, $2, $3, $4, $5, $6, $7)
        ON CONFLICT (student_name, class_name, attendance_date) 
        DO UPDATE SET 
          status = EXCLUDED.status, 
          remarks = EXCLUDED.remarks,
          tenant_id = EXCLUDED.tenant_id;
      `;
      values = [student_name, class_name, status, remarks, month, date, tenantId];
    } else {
      query = `
        INSERT INTO attendance (student_name, class_name, status, remarks, month_name, attendance_date)
        VALUES ($1, $2, $3, $4, $5, $6)
        ON CONFLICT (student_name, class_name, attendance_date) 
        DO UPDATE SET 
          status = EXCLUDED.status, 
          remarks = EXCLUDED.remarks;
      `;
      values = [student_name, class_name, status, remarks, month, date];
    }
    
    await pool.query(query, values);
  }

  // 2. Soo saarista xogta maalin gaar ah (History/Check) (tenant-scoped)
  static async getAttendanceByDate(className, date, tenantId) {
    await ensureAttendanceSchemaOnce();
    let query, values;
    if (tenantId) {
      query = `
        SELECT student_name, status, remarks 
        FROM attendance 
        WHERE class_name = $1 AND attendance_date = $2 AND tenant_id = $3;
      `;
      values = [className, date, tenantId];
    } else {
      query = `
        SELECT student_name, status, remarks 
        FROM attendance 
        WHERE class_name = $1 AND attendance_date = $2;
      `;
      values = [className, date];
    }
    const { rows } = await pool.query(query, values);
    return rows;
  }

  // 3. Xisaabinta guud ee bisha (30-ka maalmood) (tenant-scoped)
  static async getMonthlySummary(className, month, tenantId) {
    await ensureAttendanceSchemaOnce();
    const hasMonth = month && month.trim() !== '' && month.toUpperCase() !== 'ALL';
    let query, values;
    if (tenantId) {
      query = hasMonth
        ? `
          SELECT 
            student_name,
            COUNT(*) FILTER (WHERE status = 'Present') as present_days,
            COUNT(*) FILTER (WHERE status = 'Absent') as absent_days,
            ARRAY_AGG(attendance_date || ': ' || remarks) FILTER (WHERE remarks IS NOT NULL AND remarks <> '') as history_remarks
          FROM attendance
          WHERE LOWER(TRIM(class_name)) = LOWER(TRIM($1)) AND LOWER(TRIM(month_name)) = LOWER(TRIM($2)) AND (tenant_id = $3 OR tenant_id IS NULL)
          GROUP BY student_name;
        `
        : `
          SELECT 
            student_name,
            COUNT(*) FILTER (WHERE status = 'Present') as present_days,
            COUNT(*) FILTER (WHERE status = 'Absent') as absent_days,
            ARRAY_AGG(attendance_date || ': ' || remarks) FILTER (WHERE remarks IS NOT NULL AND remarks <> '') as history_remarks
          FROM attendance
          WHERE LOWER(TRIM(class_name)) = LOWER(TRIM($1)) AND (tenant_id = $2 OR tenant_id IS NULL)
          GROUP BY student_name;
        `;
      values = hasMonth ? [className, month, tenantId] : [className, tenantId];
    } else {
      query = hasMonth
        ? `
          SELECT 
            student_name,
            COUNT(*) FILTER (WHERE status = 'Present') as present_days,
            COUNT(*) FILTER (WHERE status = 'Absent') as absent_days,
            ARRAY_AGG(attendance_date || ': ' || remarks) FILTER (WHERE remarks IS NOT NULL AND remarks <> '') as history_remarks
          FROM attendance
          WHERE LOWER(TRIM(class_name)) = LOWER(TRIM($1)) AND LOWER(TRIM(month_name)) = LOWER(TRIM($2))
          GROUP BY student_name;
        `
        : `
          SELECT 
            student_name,
            COUNT(*) FILTER (WHERE status = 'Present') as present_days,
            COUNT(*) FILTER (WHERE status = 'Absent') as absent_days,
            ARRAY_AGG(attendance_date || ': ' || remarks) FILTER (WHERE remarks IS NOT NULL AND remarks <> '') as history_remarks
          FROM attendance
          WHERE LOWER(TRIM(class_name)) = LOWER(TRIM($1))
          GROUP BY student_name;
        `;
      values = hasMonth ? [className, month] : [className];
    }
    const { rows } = await pool.query(query, values);
    return rows;
  }

  // 4. Tirtiridda calaamad gaar ah (Marka dib loogu celiyo Dhawriman/Blank)
  static async deleteAttendance(studentName, className, date, tenantId) {
    await ensureAttendanceSchemaOnce();
    if (tenantId) {
      await pool.query(
        `DELETE FROM attendance
         WHERE LOWER(TRIM(student_name)) = LOWER(TRIM($1))
           AND LOWER(TRIM(class_name)) = LOWER(TRIM($2))
           AND LEFT(attendance_date::text, 10) = $3
           AND (tenant_id = $4 OR tenant_id IS NULL)`,
        [studentName, className, date, tenantId]
      );
    } else {
      await pool.query(
        `DELETE FROM attendance
         WHERE LOWER(TRIM(student_name)) = LOWER(TRIM($1))
           AND LOWER(TRIM(class_name)) = LOWER(TRIM($2))
           AND LEFT(attendance_date::text, 10) = $3`,
        [studentName, className, date]
      );
    }
  }

  // 5. Soo qaadista xogta u dhexeysa laba taariikh (Todobaadka & Bisha)
  static async getAttendanceByRange(startDate, endDate, className, tenantId) {
    await ensureAttendanceSchemaOnce();
    const hasClass = className && className.trim() !== '' && className.trim().toLowerCase() !== 'all';
    const conditions = [
      `LEFT(attendance_date::text, 10) >= $1`,
      `LEFT(attendance_date::text, 10) <= $2`
    ];
    const values = [startDate, endDate];
    let idx = 3;

    if (hasClass) {
      conditions.push(`LOWER(TRIM(class_name)) = LOWER(TRIM($${idx}))`);
      values.push(className.trim());
      idx++;
    }
    if (tenantId) {
      conditions.push(`(tenant_id = $${idx} OR tenant_id IS NULL)`);
      values.push(tenantId);
      idx++;
    }

    const query = `
      SELECT
        student_name,
        class_name,
        LEFT(attendance_date::text, 10) AS attendance_date,
        status,
        remarks,
        month_name
      FROM attendance
      WHERE ${conditions.join(' AND ')}
      ORDER BY attendance_date ASC, student_name ASC;
    `;
    const { rows } = await pool.query(query, values);
    return rows;
  }
}

module.exports = AttendanceModel;