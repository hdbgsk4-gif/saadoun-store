import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:permission_handler/permission_handler.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.init();
  await NotificationService.requestPermissions();
  runApp(const SaadounApp());
}

// ===================== التطبيق =====================
class SaadounApp extends StatelessWidget {
  const SaadounApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'متجر سعدون',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFFF8A00), // برتقالي زاهي
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFFFF8E1),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFFF8A00),
          foregroundColor: Colors.white,
          centerTitle: true,
        ),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(
          backgroundColor: Color(0xFF00C853),
          foregroundColor: Colors.white,
        ),
      ),
      home: const ProductListPage(),
    );
  }
}

// ===================== قاعدة البيانات =====================
class DBHelper {
  static Database? _db;
  static Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await openDatabase(
      p.join(await getDatabasesPath(), 'saadoun_store.db'),
      version: 1,
      onCreate: (db, v) async {
        await db.execute('''
          CREATE TABLE products(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            quantity INTEGER NOT NULL,
            productionDate TEXT,
            expiryDate TEXT,
            priceYER REAL DEFAULT 0,
            priceSAR REAL DEFAULT 0,
            priceUSD REAL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE purchases(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            productId INTEGER,
            qty INTEGER,
            date TEXT
          )
        ''');
      },
    );
    return _db!;
  }

  static Future<int> insertProduct(Map<String, dynamic> row) async {
    final db = await database;
    return db.insert('products', row);
  }

  static Future<List<Map<String, dynamic>>> getProducts() async {
    final db = await database;
    return db.query('products', orderBy: 'expiryDate ASC');
  }

  static Future<void> deleteProduct(int id) async {
    final db = await database;
    await db.delete('products', where: 'id = ?', whereArgs: [id]);
  }

  static Future<void> purchaseProduct(int productId, int qty) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('products',
          columns: ['quantity'], where: 'id = ?', whereArgs: [productId]);
      if (rows.isEmpty) return;
      final current = rows.first['quantity'] as int;
      final newQty = (current - qty).clamp(0, 1 << 30);
      await txn.update('products', {'quantity': newQty},
          where: 'id = ?', whereArgs: [productId]);
      await txn.insert('purchases', {
        'productId': productId,
        'qty': qty,
        'date': DateTime.now().toIso8601String(),
      });
    });
  }
}

// ===================== خدمة الإشعارات =====================
class NotificationService {
  static final _plugin = FlutterLocalNotificationsPlugin();

  static Future<void> init() async {
    tz.initializeTimeZones();
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    await _plugin.initialize(const InitializationSettings(android: android));
  }

  static Future<void> requestPermissions() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
    await android?.requestExactAlarmsPermission();
    await Permission.notification.request();
  }

  static Future<void> scheduleExpiryAlert(
      int id, String name, DateTime expiry) async {
    final alertDate = expiry.subtract(const Duration(days: 30));
    if (alertDate.isBefore(DateTime.now())) return;
    await _plugin.zonedSchedule(
      id,
      'تحذير: $name',
      'ينتهي بعد 30 يوماً (${expiry.year}-${expiry.month}-${expiry.day})',
      tz.TZDateTime.from(alertDate, tz.local),
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'expiry_channel',
          'تنبيهات الصلاحية',
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    );
  }
}

// ===================== صفحة المنتجات =====================
class ProductListPage extends StatefulWidget {
  const ProductListPage({super.key});
  @override
  State<ProductListPage> createState() => _ProductListPageState();
}

class _ProductListPageState extends State<ProductListPage> {
  List<Map<String, dynamic>> _products = [];
  String _currency = 'YER';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final data = await DBHelper.getProducts();
    setState(() => _products = data);
  }

  String _fmtDate(String? s) {
    if (s == null || s.isEmpty) return '-';
    return s.substring(0, 10);
  }

  double _price(Map p) {
    switch (_currency) {
      case 'SAR':
        return (p['priceSAR'] as num).toDouble();
      case 'USD':
        return (p['priceUSD'] as num).toDouble();
      default:
        return (p['priceYER'] as num).toDouble();
    }
  }

  String _currencyLabel() {
    switch (_currency) {
      case 'SAR':
        return 'ر.س';
      case 'USD':
        return '\$';
      default:
        return 'ر.ي';
    }
  }

  Future<void> _purchase(Map p) async {
    final qty = p['quantity'] as int;
    if (qty <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الكمية صفر!')),
      );
      return;
    }
    await DBHelper.purchaseProduct(p['id'] as int, 1);
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم بيع 1 من ${p['name']}')),
      );
    }
  }

  Future<void> _delete(Map p) async {
    await DBHelper.deleteProduct(p['id'] as int);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('متجر سعدون - 77777777'),
        actions: [
          PopupMenuButton<String>(
            initialValue: _currency,
            tooltip: 'العملة',
            icon: const Icon(Icons.attach_money),
            onSelected: (v) => setState(() => _currency = v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'YER', child: Text('ريال يمني')),
              PopupMenuItem(value: 'SAR', child: Text('ريال سعودي')),
              PopupMenuItem(value: 'USD', child: Text('دولار')),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            tooltip: 'تصدير PDF',
            onPressed: _products.isEmpty
                ? null
                : () => ExportService.exportPdf(_products, _currency),
          ),
          IconButton(
            icon: const Icon(Icons.description),
            tooltip: 'تصدير Word',
            onPressed: _products.isEmpty
                ? null
                : () => ExportService.exportWord(_products, _currency),
          ),
        ],
      ),
      body: _products.isEmpty
          ? const Center(child: Text('لا توجد منتجات. أضف منتجاً جديداً.'))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.builder(
                padding: const EdgeInsets.all(8),
                itemCount: _products.length,
                itemBuilder: (_, i) {
                  final pr = _products[i];
                  final expiry = DateTime.tryParse(pr['expiryDate'] ?? '');
                  final near = expiry != null &&
                      expiry.difference(DateTime.now()).inDays <= 30 &&
                      expiry.isAfter(DateTime.now());
                  return Card(
                    elevation: 3,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor:
                            near ? Colors.redAccent : Colors.greenAccent,
                        child: Text('${pr['quantity']}'),
                      ),
                      title: Text(pr['name'],
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: Text(
                        'إنتاج: ${_fmtDate(pr['productionDate'])} | '
                        'انتهاء: ${_fmtDate(pr['expiryDate'])}\n'
                        'السعر: ${_price(pr).toStringAsFixed(2)} ${_currencyLabel()}'
                        '${near ? '  ⚠️ قريب الانتهاء' : ''}',
                      ),
                      isThreeLine: true,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.shopping_cart,
                                color: Colors.green),
                            tooltip: 'بيع 1',
                            onPressed: () => _purchase(pr),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete, color: Colors.red),
                            onPressed: () => _delete(pr),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showAddDialog(),
        child: const Icon(Icons.add),
      ),
    );
  }

  Future<void> _showAddDialog() async {
    final nameCtrl = TextEditingController();
    final qtyCtrl = TextEditingController();
    final prodCtrl = TextEditingController();
    final expCtrl = TextEditingController();
    final yerCtrl = TextEditingController();
    final sarCtrl = TextEditingController();
    final usdCtrl = TextEditingController();

    final added = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة منتج'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'اسم المنتج')),
              TextField(
                  controller: qtyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'الكمية')),
              TextField(
                  controller: prodCtrl,
                  readOnly: true,
                  decoration: const InputDecoration(
                      labelText: 'تاريخ الصنع (اضغط للاختيار)'),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: ctx,
                      initialDate: DateTime.now(),
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) {
                      prodCtrl.text = d.toIso8601String().substring(0, 10);
                    }
                  }),
              TextField(
                  controller: expCtrl,
                  readOnly: true,
                  decoration: const InputDecoration(
                      labelText: 'تاريخ الانتهاء (اضغط للاختيار)'),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: ctx,
                      initialDate: DateTime.now().add(const Duration(days: 365)),
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) {
                      expCtrl.text = d.toIso8601String().substring(0, 10);
                    }
                  }),
              TextField(
                  controller: yerCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'السعر (ريال يمني)')),
              TextField(
                  controller: sarCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'السعر (ريال سعودي)')),
              TextField(
                  controller: usdCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'السعر (دولار)')),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حفظ')),
        ],
      ),
    );

    if (added != true) return;
    if (nameCtrl.text.trim().isEmpty || qtyCtrl.text.trim().isEmpty) return;

    final expiryDate = expCtrl.text.isNotEmpty ? expCtrl.text : null;
    final id = await DBHelper.insertProduct({
      'name': nameCtrl.text.trim(),
      'quantity': int.tryParse(qtyCtrl.text) ?? 0,
      'productionDate': prodCtrl.text,
      'expiryDate': expiryDate,
      'priceYER': double.tryParse(yerCtrl.text) ?? 0,
      'priceSAR': double.tryParse(sarCtrl.text) ?? 0,
      'priceUSD': double.tryParse(usdCtrl.text) ?? 0,
    });

    if (expiryDate != null) {
      final dt = DateTime.tryParse(expiryDate);
      if (dt != null) {
        await NotificationService.scheduleExpiryAlert(
            id, nameCtrl.text.trim(), dt);
      }
    }
    await _load();
  }
}

// ===================== التصدير (PDF + Word) =====================
class ExportService {
  static String currencyLabel(String c) =>
      c == 'SAR' ? 'ر.س' : (c == 'USD' ? '\$' : 'ر.ي');

  static double priceOf(Map p, String c) {
    if (c == 'SAR') return (p['priceSAR'] as num).toDouble();
    if (c == 'USD') return (p['priceUSD'] as num).toDouble();
    return (p['priceYER'] as num).toDouble();
  }

  // ------- PDF -------
  static Future<void> exportPdf(
      List<Map<String, dynamic>> products, String currency) async {
    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        build: (ctx) => [
          pw.Header(
            level: 0,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text('متجر سعدون',
                    style: pw.TextStyle(
                        fontSize: 24, fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 4),
                pw.Text('هاتف: 77777777',
                    style: const pw.TextStyle(fontSize: 14)),
                pw.Text('العملة: ${currencyLabel(currency)}',
                    style: const pw.TextStyle(fontSize: 12)),
                pw.Divider(),
              ],
            ),
          ),
          pw.TableHelper.fromTextArray(
            headerDecoration: const pw.BoxDecoration(color: PdfColors.orange),
            headerStyle: pw.TextStyle(
                fontWeight: pw.FontWeight.bold, color: PdfColors.white),
            headers: [
              'المنتج',
              'الكمية',
              'الصنع',
              'الانتهاء',
              'السعر'
            ],
            data: products
                .map((p) => [
                      p['name'] ?? '',
                      '${p['quantity']}',
                      (p['productionDate'] ?? '').toString(),
                      (p['expiryDate'] ?? '').toString(),
                      '${priceOf(p, currency).toStringAsFixed(2)} ${currencyLabel(currency)}',
                    ])
                .toList(),
          ),
        ],
      ),
    );
    await Printing.layoutPdf(onLayout: (f) async => doc.save());
  }

  // ------- Word (بصيغة RTF يفتحها Word) -------
  static Future<void> exportWord(
      List<Map<String, dynamic>> products, String currency) async {
    final buf = StringBuffer();
    buf.writeln(r'{\rtf1\ansi\deff0');
    buf.writeln(r'{\fonttbl{\f0 Arial;}}');
    buf.writeln(r'\f0\fs36\b متجر سعدون\b0\par');
    buf.writeln(r'\fs24 هاتف: 77777777\par');
    buf.writeln(
        'العملة: ${currencyLabel(currency)}\\par\\par');
    buf.writeln(r'\b المنتج | الكمية | الصنع | الانتهاء | السعر\b0\par');
    for (final p in products) {
      buf.writeln(
          '${p['name']} | ${p['quantity']} | ${p['productionDate'] ?? ''} | '
          '${p['expiryDate'] ?? ''} | '
          '${priceOf(p, currency).toStringAsFixed(2)} ${currencyLabel(currency)}\\par');
    }
    buf.writeln('}');

    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path,
        'saadoun_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.rtf'));
    await file.writeAsString(buf.toString());

    await Share.shareXFiles([XFile(file.path)],
        subject: 'متجر سعدون - قائمة المنتجات');
  }
}
