import 'package:aupp/people/view-database.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'database/database-interface.dart';

class ServiceConfig {
  /// ServiceConfig is a class that contains all the services
  /// used in different parts of the applications.

  /// The database the screens use: the person's on view, or, together,
  /// every person's read as one ([CombinedDatabase], read only).
  static final DatabaseInterface database = ViewDatabase.instance;
  static SharedPreferences? sharedPreferences;
  static String localTimezone = "Europe/London"; // set in main

  static String? packageName; // set in main.dart
  static String? version; // set in main.dart
  static Locale? currencyLocale; // set in main.dart
  static NumberFormat? currencyNumberFormat; // set in main.dart
  static NumberFormat? currencyNumberFormatWithoutGrouping; // set in main.dart

  /// Cache of per-currency [NumberFormat] instances keyed by decimal digit
  /// count. Populated lazily by [formatCurrencyAmount], cleared whenever the
  /// global format is invalidated.
  static final Map<int, NumberFormat> perCurrencyNumberFormatCache = {};

}
