const pool = require('../config/db');
const { ensureTenantColumn } = require('../utils/tenantIsolation');

let _attendanceSchemaReady = false;
async function ensureAttendanceSchemaOnce() {
  if (_attendanceSchemaReady) return;
  await ensureTenantColumn('attendance').catch(() => {});
  _attendanceSchemaReady = true;
}

class AttendanceModel {
  // 1. Kaydinta Attendance-ka (Mar labaad lama xaadirin karo - Waa la xaadiriyey)
  static async saveAttendance(data, tenantId) {
    await ensureAttendanceSchemaOnce();
    const { student_name, class_name, status, remarks, month, date } = data;
    const datePrefix = String(date || '').slice(0, 10);

    // Hubi in ardaygan maalintan hore loo xaadiriyey
    const checkQuery = tenantId
      ? `SELECT status FROM attendance
         WHERE LOWER(TRIM(student_name)) = LOWER(TRIM($1))
           AND LOWER(TRIM(class_name)) = LOWER(TRIM($2))
           AND LEFT(attendance_date::text, 10) = $3
           AND (tenant_id = $4 OR tenant_id IS NULL)
         LIMIT 1;`
      : `SELECT status FROM attendance
         WHERE LOWER(TRIM(student_name)) = LOWER(TRIM($1))
           AND LOWER(TRIM(class_name)) = LOWER(TRIM($2))
           AND LEFT(attendance_date::text, 10) = $3
         LIMIT 1;`;
    const checkValues = tenantId
      ? [student_name, class_name, datePrefix, tenantId]
      : [student_name, class_name, datePrefix];
    const existing = await pool.query(checkQuery, checkValues);
    if (existing.rows.length > 0) {
      return {
        alreadyMarked: true,
        status: existing.rows[0].status,
        message: 'Waa la xaadiriyey',
      };
    }

    let query, values;
    if (tenantId) {
      query = `
        INSERT INTO attendance (student_name, class_name, status, remarks, month_name, attendance_date, tenant_id)
        VALUES ($1, $2, $3, $4, $5, $6, $7)
        ON CONFLICT (student_name, class_name, attendance_date)
        DO NOTHING;
      `;
      values = [student_name, class_name, status, remarks, month, datePrefix, tenantId];
    } else {
      query = `
        INSERT INTO attendance (student_name, class_name, status, remarks, month_name, attendance_date)
        VALUES ($1, $2, $3, $4, $5, $6)
        ON CONFLICT (student_name, class_name, attendance_date)
        DO NOTHING;
      `;
      values = [student_name, class_name, status, remarks, month, datePrefix];
    }

    await pool.query(query, values);
    return { alreadyMarked: false, saved: true };
  }

  // 2. Soo saarista xogta maalin gaar ah (History/Check) (tenant-scoped)
  static async getAttendanceByDate(className, date, tenantId) {
    await ensureAttendanceSchemaOnce();
    const datePrefix = String(date || '').slice(0, 10);
    let query, values;
    if (tenantId) {
      query = `
        SELECT student_name, class_name, status, remarks 
        FROM attendance 
        WHERE LOWER(TRIM(class_name)) = LOWER(TRIM($1))
          AND LEFT(attendance_date::text, 10) = $2
          AND (tenant_id = $3 OR tenant_id IS NULL);
      `;
      values = [className, datePrefix, tenantId];
    } else {
      query = `
        SELECT student_name, class_name, status, remarks 
        FROM attendance 
        WHERE LOWER(TRIM(class_name)) = LOWER(TRIM($1))
          AND LEFT(attendance_date::text, 10) = $2;
      `;
      values = [className, datePrefix];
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

  // 6. All Reset dhammaan fasallada (marka bishu dhammaato ama reset guud)
  static async resetAllAttendance(tenantId, yearMonth = null) {
    await ensureAttendanceSchemaOnce();
    const hasYearMonth = yearMonth && /^\d{4}-\d{2}$/.test(String(yearMonth).trim());
    let query, values;

    if (tenantId && hasYearMonth) {
      query = `
        DELETE FROM attendance
        WHERE LEFT(attendance_date::text, 7) = $1
          AND (tenant_id = $2 OR tenant_id IS NULL);
      `;
      values = [String(yearMonth).trim(), tenantId];
    } else if (tenantId) {
      query = `DELETE FROM attendance WHERE tenant_id = $1 OR tenant_id IS NULL;`;
      values = [tenantId];
    } else if (hasYearMonth) {
      query = `DELETE FROM attendance WHERE LEFT(attendance_date::text, 7) = $1;`;
      values = [String(yearMonth).trim()];
    } else {
      query = `DELETE FROM attendance;`;
      values = [];
    }

    const result = await pool.query(query, values);
    return { deletedCount: result.rowCount || 0 };
  }
}

module.exports = AttendanceModel;