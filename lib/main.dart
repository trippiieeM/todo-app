// main.dart
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

/// Full-featured offline ToDo app in one file
/// - Persisted with SharedPreferences
/// - Local scheduled notifications with timezone-aware scheduling
/// - Add/Edit/Delete, Search, Sort, Filter, Priority, Repeat, Reminder
/// - Daily summary at 8:00 AM
/// - Dark mode + Accent color (persisted)

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  tz.initializeTimeZones();
  runApp(const MyApp());
}

// --------------------------- Task model ---------------------------
class Task {
  String id;
  String title;
  DateTime dueDate;
  bool isDone;
  String priority; // "Low","Medium","High"
  String repeat; // "none","daily","weekly"
  int reminderMinutes; // minutes before dueDate to notify

  Task({
    required this.id,
    required this.title,
    required this.dueDate,
    this.isDone = false,
    this.priority = 'Medium',
    this.repeat = 'none',
    this.reminderMinutes = 5,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'dueDate': dueDate.toIso8601String(),
        'isDone': isDone,
        'priority': priority,
        'repeat': repeat,
        'reminderMinutes': reminderMinutes,
      };

  factory Task.fromJson(Map<String, dynamic> map) => Task(
        id: map['id'],
        title: map['title'],
        dueDate: DateTime.parse(map['dueDate']),
        isDone: map['isDone'] ?? false,
        priority: map['priority'] ?? 'Medium',
        repeat: map['repeat'] ?? 'none',
        reminderMinutes: (map['reminderMinutes'] ?? 5) as int,
      );
}

// --------------------------- App ---------------------------
class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  ThemeMode themeMode = ThemeMode.light;
  bool isDark = false;
  Color accentColor = Colors.teal;
  String accentName = 'teal';

  @override
  void initState() {
    super.initState();
    _loadThemePrefs();
  }

  Future<void> _loadThemePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final savedDark = prefs.getBool('isDarkMode') ?? false;
    final savedAccent = prefs.getString('accentColor') ?? 'teal';

    setState(() {
      isDark = savedDark;
      themeMode = isDark ? ThemeMode.dark : ThemeMode.light;
      accentName = savedAccent;
      accentColor = _colorFromName(accentName);
    });
  }

  Future<void> _toggleTheme(bool dark) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isDarkMode', dark);
    setState(() {
      isDark = dark;
      themeMode = isDark ? ThemeMode.dark : ThemeMode.light;
    });
  }

  Future<void> _changeAccent(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('accentColor', name);
    setState(() {
      accentName = name;
      accentColor = _colorFromName(name);
    });
  }

  Color _colorFromName(String name) {
    switch (name) {
      case 'red':
        return Colors.red;
      case 'blue':
        return Colors.blue;
      case 'orange':
        return Colors.orange;
      case 'purple':
        return Colors.purple;
      case 'green':
        return Colors.green;
      default:
        return Colors.teal;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ThemeData(
      useMaterial3: true,
      colorSchemeSeed: accentColor,
      brightness: Brightness.light,
    );
    final darkTheme = ThemeData(
      useMaterial3: true,
      colorSchemeSeed: accentColor,
      brightness: Brightness.dark,
    );

    return MaterialApp(
      title: 'Offline ToDo',
      theme: theme,
      darkTheme: darkTheme,
      themeMode: themeMode,
      home: HomeScreen(
        onThemeChanged: _toggleTheme,
        isDark: isDark,
        onAccentChanged: _changeAccent,
        accentName: accentName,
      ),
      debugShowCheckedModeBanner: false,
    );
  }
}

// --------------------------- HomeScreen ---------------------------
class HomeScreen extends StatefulWidget {
  final Future<void> Function(bool) onThemeChanged;
  final Future<void> Function(String) onAccentChanged;
  final bool isDark;
  final String accentName;

  const HomeScreen({
    super.key,
    required this.onThemeChanged,
    required this.isDark,
    required this.onAccentChanged,
    required this.accentName,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  // data
  List<Task> tasks = [];

  // ui helpers
  final TextEditingController searchController = TextEditingController();
  String searchQuery = '';
  String sortOption = 'date'; // date, az, done, notdone
  String filterOption = 'all'; // all, pending, completed

  // notifications
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  @override
  void initState() {
    super.initState();
    _initNotifications();
    _loadTasks();
  }

  // ---------------- Notifications ----------------
  Future<void> _initNotifications() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    final settings = InitializationSettings(android: android);
    await _localNotifications.initialize(settings);

    // ensure daily summary scheduled (re-schedule on startup)
    await _scheduleDailySummary();
    // re-schedule existing task notifications (in case device restarted)
    for (final t in tasks) {
      await _scheduleTaskNotification(t);
    }
  }

  // schedule single notification for given task according to repeat/reminder
  Future<void> _scheduleTaskNotification(Task t) async {
    // choose id from hash of task id and type (so we can have unique ids)
    final id = t.id.hashCode;

    final androidDetails = AndroidNotificationDetails(
      'todo_channel',
      'ToDo Notifications',
      channelDescription: 'Reminders for tasks',
      importance: Importance.max,
      priority: Priority.high,
      ticker: 'ticker',
    );

    final platformDetails = NotificationDetails(android: androidDetails);

    final scheduled = t.dueDate.subtract(Duration(minutes: t.reminderMinutes));
    final tz.TZDateTime tzScheduled = tz.TZDateTime.from(scheduled, tz.local);

    if (t.repeat == 'none') {
      if (tzScheduled.isAfter(tz.TZDateTime.now(tz.local))) {
        await _localNotifications.zonedSchedule(
          id,
          'Upcoming: ${t.title}',
          'Due at ${_formatTime(t.dueDate)}',
          tzScheduled,
          platformDetails,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          androidAllowWhileIdle: true,
          matchDateTimeComponents: DateTimeComponents.dateAndTime,
        );
      }
    } else if (t.repeat == 'daily') {
      // schedule daily at that time (reminder minutes applied)
      final tzDaily = tz.TZDateTime(
        tz.local,
        tz.TZDateTime.now(tz.local).year,
        tz.TZDateTime.now(tz.local).month,
        tz.TZDateTime.now(tz.local).day,
        tzScheduled.hour,
        tzScheduled.minute,
      );
      var first = tzDaily;
      if (first.isBefore(tz.TZDateTime.now(tz.local))) first = first.add(const Duration(days: 1));
      await _localNotifications.zonedSchedule(
        id,
        'Daily: ${t.title}',
        'Due at ${_formatTime(t.dueDate)}',
        first,
        platformDetails,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        androidAllowWhileIdle: true,
        matchDateTimeComponents: DateTimeComponents.time,
      );
    } else if (t.repeat == 'weekly') {
      // weekly at dayOfWeek + time
      final weekday = t.dueDate.weekday; // 1..7 Mon..Sun
      final now = tz.TZDateTime.now(tz.local);
      tz.TZDateTime scheduledWeek = tz.TZDateTime(
        tz.local,
        now.year,
        now.month,
        now.day,
        tzScheduled.hour,
        tzScheduled.minute,
      );
      // move forward to desired weekday
      while (scheduledWeek.weekday != weekday || scheduledWeek.isBefore(tz.TZDateTime.now(tz.local))) {
        scheduledWeek = scheduledWeek.add(const Duration(days: 1));
      }
      await _localNotifications.zonedSchedule(
        id,
        'Weekly: ${t.title}',
        'Due at ${_formatTime(t.dueDate)}',
        scheduledWeek,
        platformDetails,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        androidAllowWhileIdle: true,
        matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
      );
    }
  }

  Future<void> _cancelTaskNotification(Task t) async {
    final id = t.id.hashCode;
    await _localNotifications.cancel(id);
  }

  Future<void> _scheduleDailySummary() async {
    const id = 999999;
    final androidDetails = AndroidNotificationDetails(
      'daily_summary_channel',
      'Daily Summary',
      channelDescription: 'Morning summary of today\'s tasks',
      importance: Importance.high,
    );
    final platformDetails = NotificationDetails(android: androidDetails);

    tz.TZDateTime scheduled = _nextInstanceOfHour(8, 0); // 8:00 AM
    await _localNotifications.zonedSchedule(
      id,
      "Today's Tasks",
      _buildTodaySummaryText(),
      scheduled,
      platformDetails,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      androidAllowWhileIdle: true,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  }

  tz.TZDateTime _nextInstanceOfHour(int hour, int minute) {
    final now = tz.TZDateTime.now(tz.local);
    var scheduled = tz.TZDateTime(tz.local, now.year, now.month, now.day, hour, minute);
    if (scheduled.isBefore(now)) scheduled = scheduled.add(const Duration(days: 1));
    return scheduled;
  }

  String _buildTodaySummaryText() {
    final now = DateTime.now();
    final todayList = tasks.where((t) =>
        t.dueDate.year == now.year && t.dueDate.month == now.month && t.dueDate.day == now.day);
    if (todayList.isEmpty) return 'No tasks for today 🎉';
    final items = todayList
        .map((t) => '• ${t.title} at ${_formatTime(t.dueDate)}')
        .join('\n');
    // Notifications have small content length — keep the primary line short
    final firstLine = todayList.map((t) => '${t.title} (${_formatTime(t.dueDate)})').take(3).join(', ');
    return firstLine.isEmpty ? 'Tasks for today' : firstLine;
  }

  String _formatTime(DateTime d) {
    final hour = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final minute = d.minute.toString().padLeft(2, '0');
    final ampm = d.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $ampm';
  }

  // ---------------- Persistence ----------------
  Future<void> _saveTasks() async {
    final prefs = await SharedPreferences.getInstance();
    final data = tasks.map((t) => t.toJson()).toList();
    await prefs.setString('tasks', jsonEncode(data));
    // reschedule daily summary & task notifications
    await _scheduleDailySummary();
    for (final t in tasks) {
      await _cancelTaskNotification(t);
      await _scheduleTaskNotification(t);
    }
  }

  Future<void> _loadTasks() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('tasks');
    if (raw == null) return;
    final list = jsonDecode(raw) as List;
    setState(() {
      tasks = list.map((e) => Task.fromJson(e as Map<String, dynamic>)).toList();
    });

    // schedule notifications for loaded tasks
    for (final t in tasks) {
      await _scheduleTaskNotification(t);
    }
  }

  // ---------------- Task operations ----------------
  Future<void> _addTask(Task t) async {
    setState(() => tasks.add(t));
    await _saveTasks();
    await _scheduleTaskNotification(t);
  }

  Future<void> _updateTask(Task t) async {
    final idx = tasks.indexWhere((x) => x.id == t.id);
    if (idx != -1) {
      setState(() => tasks[idx] = t);
      await _saveTasks();
    }
  }

  Future<void> _deleteTask(Task t) async {
    await _cancelTaskNotification(t);
    setState(() => tasks.removeWhere((x) => x.id == t.id));
    await _saveTasks();
  }

  Future<void> _toggleDone(Task t) async {
    t.isDone = !t.isDone;
    await _updateTask(t);
  }

  // ---------------- UI helpers ----------------
  Task? _getNextUpcoming() {
    final now = DateTime.now();
    final upcoming = tasks.where((t) => !t.isDone && t.dueDate.isAfter(now)).toList();
    if (upcoming.isEmpty) return null;
    upcoming.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return upcoming.first;
  }

  List<Task> get _filteredSortedTasks {
    List<Task> list = tasks.toList();

    // search
    if (searchQuery.trim().isNotEmpty) {
      final q = searchQuery.trim().toLowerCase();
      list = list.where((t) => t.title.toLowerCase().contains(q)).toList();
    }

    // filter
    if (filterOption == 'pending') {
      list = list.where((t) => !t.isDone).toList();
    } else if (filterOption == 'completed') {
      list = list.where((t) => t.isDone).toList();
    }

    // sort
    switch (sortOption) {
      case 'date':
        list.sort((a, b) => a.dueDate.compareTo(b.dueDate));
        break;
      case 'az':
        list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
        break;
      case 'done':
        list.sort((a, b) => b.isDone.toString().compareTo(a.isDone.toString()));
        break;
      case 'notdone':
        list.sort((a, b) => a.isDone.toString().compareTo(b.isDone.toString()));
        break;
    }
    return list;
  }

  // ---------------- Dialogs: Add / Edit ----------------
  Future<void> _showAddTaskDialog() async {
    String title = '';
    DateTime? pickedDateTime;
    String priority = 'Medium';
    String repeat = 'none';
    int reminder = 5;

    await showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(builder: (context, setStateDialog) {
          return AlertDialog(
            title: const Text('Add Task'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    decoration: const InputDecoration(labelText: 'Title'),
                    onChanged: (v) => title = v,
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(pickedDateTime == null
                        ? 'Pick Due Date & Time'
                        : '${pickedDateTime!.toLocal()}'),
                    trailing: const Icon(Icons.calendar_today),
                    onTap: () async {
                      final date = await showDatePicker(
                        context: context,
                        initialDate: DateTime.now(),
                        firstDate: DateTime.now(),
                        lastDate: DateTime(2100),
                      );
                      if (date != null) {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.now(),
                        );
                        if (time != null) {
                          setStateDialog(() {
                            pickedDateTime = DateTime(
                              date.year,
                              date.month,
                              date.day,
                              time.hour,
                              time.minute,
                            );
                          });
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: priority,
                    items: const [
                      DropdownMenuItem(value: 'Low', child: Text('Low')),
                      DropdownMenuItem(value: 'Medium', child: Text('Medium')),
                      DropdownMenuItem(value: 'High', child: Text('High')),
                    ],
                    onChanged: (v) => setStateDialog(() => priority = v!),
                    decoration: const InputDecoration(labelText: 'Priority'),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: repeat,
                    items: const [
                      DropdownMenuItem(value: 'none', child: Text('Do not repeat')),
                      DropdownMenuItem(value: 'daily', child: Text('Repeat Daily')),
                      DropdownMenuItem(value: 'weekly', child: Text('Repeat Weekly')),
                    ],
                    onChanged: (v) => setStateDialog(() => repeat = v!),
                    decoration: const InputDecoration(labelText: 'Repeat'),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    value: reminder,
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('1 minute before')),
                      DropdownMenuItem(value: 5, child: Text('5 minutes before')),
                      DropdownMenuItem(value: 10, child: Text('10 minutes before')),
                      DropdownMenuItem(value: 30, child: Text('30 minutes before')),
                      DropdownMenuItem(value: 60, child: Text('1 hour before')),
                    ],
                    onChanged: (v) => setStateDialog(() => reminder = v!),
                    decoration: const InputDecoration(labelText: 'Reminder'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () {
                  if (title.trim().isEmpty || pickedDateTime == null) return;
                  final t = Task(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    title: title.trim(),
                    dueDate: pickedDateTime!,
                    priority: priority,
                    repeat: repeat,
                    reminderMinutes: reminder,
                  );
                  Navigator.pop(context);
                  _addTask(t);
                },
                child: const Text('Add'),
              ),
            ],
          );
        });
      },
    );
  }

  Future<void> _showEditTaskDialog(Task task) async {
    String title = task.title;
    DateTime editedDate = task.dueDate;
    String priority = task.priority;
    String repeat = task.repeat;
    int reminder = task.reminderMinutes;

    await showDialog(
      context: context,
      builder: (ctx) {
        final TextEditingController titleController = TextEditingController(text: title);
        return StatefulBuilder(builder: (context, setStateDialog) {
          return AlertDialog(
            title: const Text('Edit Task'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleController,
                    decoration: const InputDecoration(labelText: 'Title'),
                    onChanged: (v) => title = v,
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${editedDate.toLocal()}'),
                    trailing: const Icon(Icons.calendar_today),
                    onTap: () async {
                      final date = await showDatePicker(
                        context: context,
                        initialDate: editedDate,
                        firstDate: DateTime.now().subtract(const Duration(days: 365)),
                        lastDate: DateTime(2100),
                      );
                      if (date != null) {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.fromDateTime(editedDate),
                        );
                        if (time != null) {
                          setStateDialog(() {
                            editedDate = DateTime(date.year, date.month, date.day, time.hour, time.minute);
                          });
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: priority,
                    items: const [
                      DropdownMenuItem(value: 'Low', child: Text('Low')),
                      DropdownMenuItem(value: 'Medium', child: Text('Medium')),
                      DropdownMenuItem(value: 'High', child: Text('High')),
                    ],
                    onChanged: (v) => setStateDialog(() => priority = v!),
                    decoration: const InputDecoration(labelText: 'Priority'),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: repeat,
                    items: const [
                      DropdownMenuItem(value: 'none', child: Text('Do not repeat')),
                      DropdownMenuItem(value: 'daily', child: Text('Repeat Daily')),
                      DropdownMenuItem(value: 'weekly', child: Text('Repeat Weekly')),
                    ],
                    onChanged: (v) => setStateDialog(() => repeat = v!),
                    decoration: const InputDecoration(labelText: 'Repeat'),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    value: reminder,
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('1 minute before')),
                      DropdownMenuItem(value: 5, child: Text('5 minutes before')),
                      DropdownMenuItem(value: 10, child: Text('10 minutes before')),
                      DropdownMenuItem(value: 30, child: Text('30 minutes before')),
                      DropdownMenuItem(value: 60, child: Text('1 hour before')),
                    ],
                    onChanged: (v) => setStateDialog(() => reminder = v!),
                    decoration: const InputDecoration(labelText: 'Reminder'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  // delete
                  Navigator.pop(context);
                  await _deleteTask(task);
                },
                child: const Text('Delete', style: TextStyle(color: Colors.red)),
              ),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () async {
                  title = titleController.text.trim();
                  if (title.isEmpty) return;
                  final updated = Task(
                    id: task.id,
                    title: title,
                    dueDate: editedDate,
                    isDone: task.isDone,
                    priority: priority,
                    repeat: repeat,
                    reminderMinutes: reminder,
                  );
                  Navigator.pop(context);
                  await _cancelTaskNotification(task);
                  await _updateTask(updated);
                  await _scheduleTaskNotification(updated);
                },
                child: const Text('Save'),
              ),
            ],
          );
        });
      },
    );
  }

  // ---------------- UI Widgets ----------------
  Widget _buildNextTaskCard() {
    final next = _getNextUpcoming();
    if (next == null) {
      return Card(
        margin: const EdgeInsets.all(12),
        color: Colors.green[50],
        child: const ListTile(
          leading: Icon(Icons.emoji_events_outlined, color: Colors.green),
          title: Text('No upcoming tasks 🎉'),
          subtitle: Text('You have no pending tasks scheduled.'),
        ),
      );
    }
    return GestureDetector(
      onTap: () => _showEditTaskDialog(next),
      child: Card(
        margin: const EdgeInsets.all(12),
        color: Colors.orange[50],
        child: ListTile(
          leading: const Icon(Icons.alarm, color: Colors.orange),
          title: Text(next.title, style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text('${_formatTime(next.dueDate)} • ${next.priority}'),
          trailing: const Icon(Icons.edit, color: Colors.orange),
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12.0),
      child: TextField(
        controller: searchController,
        decoration: InputDecoration(
          hintText: 'Search tasks...',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: searchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () => setState(() {
                    searchQuery = '';
                    searchController.clear();
                  }),
                )
              : null,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onChanged: (v) => setState(() => searchQuery = v),
      ),
    );
  }

  Widget _buildStats() {
    final total = tasks.length;
    final done = tasks.where((t) => t.isDone).length;
    final pending = total - done;
    return Padding(
      padding: const EdgeInsets.all(12.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          Chip(label: Text('All: $total')),
          Chip(label: Text('Done: $done')),
          Chip(label: Text('Pending: $pending')),
        ],
      ),
    );
  }

  Widget _buildSortAndFilterRow() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: DropdownButtonFormField<String>(
              value: sortOption,
              decoration: const InputDecoration(labelText: 'Sort'),
              items: const [
                DropdownMenuItem(value: 'date', child: Text('By Date')),
                DropdownMenuItem(value: 'az', child: Text('A–Z')),
                DropdownMenuItem(value: 'done', child: Text('Completed first')),
                DropdownMenuItem(value: 'notdone', child: Text('Incomplete first')),
              ],
              onChanged: (v) => setState(() => sortOption = v ?? 'date'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: DropdownButtonFormField<String>(
              value: filterOption,
              decoration: const InputDecoration(labelText: 'Filter'),
              items: const [
                DropdownMenuItem(value: 'all', child: Text('All')),
                DropdownMenuItem(value: 'pending', child: Text('Pending')),
                DropdownMenuItem(value: 'completed', child: Text('Completed')),
              ],
              onChanged: (v) => setState(() => filterOption = v ?? 'all'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTaskCard(Task t) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: ListTile(
        onTap: () => _showEditTaskDialog(t),
        onLongPress: () => _showEditTaskDialog(t),
        title: Text(
          t.title,
          style: TextStyle(
            decoration: t.isDone ? TextDecoration.lineThrough : null,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text('${t.priority} • ${_formatTime(t.dueDate)} • ${t.repeat != 'none' ? t.repeat : 'one-time'}'),
        leading: Checkbox(
          value: t.isDone,
          onChanged: (_) => _toggleDone(t),
        ),
        trailing: IconButton(
          icon: const Icon(Icons.delete, color: Colors.red),
          onPressed: () => _deleteTask(t),
        ),
      ),
    );
  }

  // ---------------- Build ----------------
  @override
  Widget build(BuildContext context) {
    final filtered = _filteredSortedTasks;
    final accent = Theme.of(context).colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Offline ToDo'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.color_lens),
            onSelected: (v) async => widget.onAccentChanged(v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'teal', child: Text('Teal')),
              PopupMenuItem(value: 'red', child: Text('Red')),
              PopupMenuItem(value: 'blue', child: Text('Blue')),
              PopupMenuItem(value: 'orange', child: Text('Orange')),
              PopupMenuItem(value: 'purple', child: Text('Purple')),
              PopupMenuItem(value: 'green', child: Text('Green')),
            ],
          ),
          Switch(
            value: widget.isDark,
            onChanged: (v) => widget.onThemeChanged(v),
            activeColor: accent,
          ),
        ],
      ),
      body: Column(
        children: [
          _buildNextTaskCard(),
          _buildSearchBar(),
          _buildSortAndFilterRow(),
          _buildStats(),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        Icon(Icons.task_alt, size: 64, color: Colors.grey),
                        SizedBox(height: 8),
                        Text('No tasks found'),
                      ],
                    ),
                  )
                : ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (_, i) => _buildTaskCard(filtered[i]),
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _showAddTaskDialog,
        child: const Icon(Icons.add),
      ),
    );
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }
}
