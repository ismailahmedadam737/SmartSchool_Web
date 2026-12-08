const express = require('express');
const router = express.Router();
const attendanceController = require('../controllers/attendanceController');

// 1. Submit/Update Attendance
router.post('/submit', attendanceController.submitAttendance);

// 2. Get Daily History
router.get('/report/daily', attendanceController.getDailyReport);

// 3. Get Monthly Summary
router.get('/report/monthly', attendanceController.getSummary);

// 4. Get Date Range Attendance (Weekly & Monthly Grid)
router.get('/report/range', attendanceController.getRangeReport);

// 5. All Reset dhammaan fasallada (Month-end / Full Reset)
router.delete('/reset', attendanceController.resetAllAttendance);
router.post('/reset', attendanceController.resetAllAttendance);

module.exports = router;