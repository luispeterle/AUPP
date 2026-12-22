import 'package:aupp/services/database/data-changes.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/api/api-client.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/api/worker.dart';
import 'package:aupp/api/portable-prefs.dart';
import 'package:aupp/api/api-database.dart';
import 'package:aupp/api/api-sql.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:aupp/people/person-wallets.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/people/other-cards.dart';
import 'package:aupp/people/people.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:flutter/material.dart';
import 'package:aupp/components/known-tags.dart';
import 'package:aupp/helpers/datetime-utility-functions.dart';
import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:timezone/timezone.dart' as tz;

import 'dinzo-api.dart';
import 'dinzo-config.dart';
import 'dinzo-models.dart';
import 'dinzo-taxes.dart';
import 'daily-money.dart';
import 'dinzo-link.dart';
import 'dinzo-sync-log.dart';

/// The Dinzo as the app sees it: its categories as the app's, the config
/// the server's sync follows, and edits sent back through the home server.
class DinzoSyncService {
  static final _logger = Logger.withClass(DinzoSyncService);

  /// Tag every hand-entered record carries (and cannot drop), so records that
  /// exist only in AUPP are easy to tell apart from Dinzo imports.
  static const String manualTag = 'Manual';

  /// Tag of hand-entered moves between wallets (caixinhas): money only set
  /// aside on paper, nothing happened at the bank.
  static const String virtualTag = 'Virtual';

  /// Tag of estimate patterns: forecast entries (salary, average monthly
  /// costs, a known future expense) that show up in future months but never
  /// become real records; each occurrence vanishes when its day arrives.
  static const String estimateTag = 'Estimativa';

  /// Tag of money paid in cash (paper money). A new hand-entered record
  /// starts with it, unless it is an estimate, a transfer or a Pix / boleto.
  static const String cashTag = 'Dinheiro';

  /// Icons for the Dinzo top-level categories, used when the sync creates
  /// them in AUPP.
  static final Map<String, IconData> categoryIcons = {
    'Alimentação': FontAwesomeIcons.burger.data,
    'Assinaturas/Serviços': FontAwesomeIcons.receipt.data,
    'Compras': FontAwesomeIcons.bagShopping.data,
    'Cuidado Pessoal': FontAwesomeIcons.handsBubbles.data,
    'Dívidas/Empréstimos': FontAwesomeIcons.fileInvoiceDollar.data,
    'Educação': FontAwesomeIcons.graduationCap.data,
    'Impostos/Taxas': FontAwesomeIcons.landmark.data,
    'Investimentos': FontAwesomeIcons.coins.data,
    'Lazer/Hobbies': FontAwesomeIcons.faceLaughBeam.data,
    'Moradia': FontAwesomeIcons.house.data,
    'Outros': FontAwesomeIcons.tag.data,
    'Pets': FontAwesomeIcons.paw.data,
    'Salário': FontAwesomeIcons.moneyBillWave.data,
    'Saúde': FontAwesomeIcons.stethoscope.data,
    'Supermercado': FontAwesomeIcons.cartShopping.data,
    'Transporte': FontAwesomeIcons.car.data,
    'Vestuário': FontAwesomeIcons.socks.data,
    'Viagens': FontAwesomeIcons.planeDeparture.data,
    'Sem categoria': FontAwesomeIcons.question.data,
  };

  /// Icons for Dinzo subcategories; any other subcategory uses its parent's.
  static final Map<String, IconData> subcategoryIcons = {
    'Restaurante': FontAwesomeIcons.pizzaSlice.data,
    'Delivery': FontAwesomeIcons.motorcycle.data,
    'Cafeteria': FontAwesomeIcons.mugHot.data,
    'Padaria': FontAwesomeIcons.breadSlice.data,
    'Streamings': FontAwesomeIcons.circlePlay.data,
    'Televisão': FontAwesomeIcons.tv.data,
    'Telefone/Celular': FontAwesomeIcons.phone.data,
    'Jogos': FontAwesomeIcons.gamepad.data,
    'Aplicativos': FontAwesomeIcons.mobileScreen.data,
    'Cabeleireiro/Barbeiro': FontAwesomeIcons.scissors.data,
    'Higiene Pessoal': FontAwesomeIcons.pumpSoap.data,
    'Manicure': FontAwesomeIcons.handSparkles.data,
    'Maquiagem': FontAwesomeIcons.wandMagicSparkles.data,
    'Cartão de Crédito': FontAwesomeIcons.creditCard.data,
    'Cheque Especial': FontAwesomeIcons.moneyCheck.data,
    'Consórcio': FontAwesomeIcons.peopleGroup.data,
    'Empréstimo': FontAwesomeIcons.handHoldingDollar.data,
    'Empréstimo Consignado': FontAwesomeIcons.fileSignature.data,
    'Encargos': FontAwesomeIcons.percent.data,
    'Financiamento': FontAwesomeIcons.sackDollar.data,
    'Renegociação': FontAwesomeIcons.handshake.data,
    'Cursos': FontAwesomeIcons.chalkboardUser.data,
    'Escola': FontAwesomeIcons.school.data,
    'Faculdade': FontAwesomeIcons.userGraduate.data,
    'Materiais e Livros': FontAwesomeIcons.book.data,
    'Anuidade Cartão': FontAwesomeIcons.calendarDays.data,
    'Imposto de Renda': FontAwesomeIcons.fileInvoice.data,
    'Tarifa Bancária': FontAwesomeIcons.buildingColumns.data,
    'Tributos': FontAwesomeIcons.scaleBalanced.data,
    'Aplicação': FontAwesomeIcons.arrowTrendUp.data,
    'Juros': FontAwesomeIcons.percent.data,
    'Proventos': FontAwesomeIcons.moneyBillTrendUp.data,
    'Retirada': FontAwesomeIcons.arrowTrendDown.data,
    'Bares': FontAwesomeIcons.beerMugEmpty.data,
    'Cinema': FontAwesomeIcons.film.data,
    'Esportes': FontAwesomeIcons.futbol.data,
    'Parques': FontAwesomeIcons.tree.data,
    'Shows e Eventos': FontAwesomeIcons.music.data,
    'Teatro': FontAwesomeIcons.masksTheater.data,
    'Aluguel/Prestação': FontAwesomeIcons.key.data,
    'Condomínio': FontAwesomeIcons.building.data,
    'Diarista': FontAwesomeIcons.broom.data,
    'Eletrodomésticos': FontAwesomeIcons.blender.data,
    'Gás': FontAwesomeIcons.fire.data,
    'IPTU': FontAwesomeIcons.landmark.data,
    'Internet': FontAwesomeIcons.wifi.data,
    'Luz': FontAwesomeIcons.lightbulb.data,
    'Móveis': FontAwesomeIcons.couch.data,
    'Reformas': FontAwesomeIcons.hammer.data,
    'Seguro Residencial': FontAwesomeIcons.houseLock.data,
    'Água': FontAwesomeIcons.faucet.data,
    'Presentes/Doações': FontAwesomeIcons.gift.data,
    'Transferência': FontAwesomeIcons.rightLeft.data,
    'Acessórios Pet': FontAwesomeIcons.bone.data,
    'Alimentação Pet': FontAwesomeIcons.bowlFood.data,
    'Banho/Tosa': FontAwesomeIcons.shower.data,
    'Medicamentos': FontAwesomeIcons.prescriptionBottleMedical.data,
    'Veterinário': FontAwesomeIcons.userDoctor.data,
    '13° Salário': FontAwesomeIcons.calendarPlus.data,
    'Aposentadoria': FontAwesomeIcons.personCane.data,
    'Comissão': FontAwesomeIcons.percent.data,
    'Férias': FontAwesomeIcons.umbrellaBeach.data,
    'Hora extra': FontAwesomeIcons.clock.data,
    'Trabalho': FontAwesomeIcons.briefcase.data,
    'Vale alimentação': FontAwesomeIcons.cartShopping.data,
    'Academia': FontAwesomeIcons.dumbbell.data,
    'Consultas': FontAwesomeIcons.userDoctor.data,
    'Dentista': FontAwesomeIcons.tooth.data,
    'Exames': FontAwesomeIcons.syringe.data,
    'Farmácia': FontAwesomeIcons.pills.data,
    'Plano Odontológico': FontAwesomeIcons.teeth.data,
    'Plano de Saúde': FontAwesomeIcons.heartPulse.data,
    'Seguro de Vida': FontAwesomeIcons.shieldHalved.data,
    'Combustível': FontAwesomeIcons.gasPump.data,
    'Estacionamento': FontAwesomeIcons.squareParking.data,
    'IPVA': FontAwesomeIcons.idCard.data,
    'Lavação': FontAwesomeIcons.sprayCanSparkles.data,
    'Licenciamento': FontAwesomeIcons.fileContract.data,
    'Manutenção': FontAwesomeIcons.wrench.data,
    'Multa': FontAwesomeIcons.triangleExclamation.data,
    'Pedágio': FontAwesomeIcons.road.data,
    'Prestação': FontAwesomeIcons.carSide.data,
    'Seguro do Carro': FontAwesomeIcons.carBurst.data,
    'Taxi/Uber': FontAwesomeIcons.taxi.data,
    'Transporte Público': FontAwesomeIcons.bus.data,
    'Acessórios': FontAwesomeIcons.glasses.data,
    'Calçados': FontAwesomeIcons.shoePrints.data,
    'Roupas': FontAwesomeIcons.shirt.data,
    'Hotel': FontAwesomeIcons.bed.data,
    'Passagem': FontAwesomeIcons.ticket.data,
    'Passeio': FontAwesomeIcons.mountainSun.data,
  };

  /// A category as the sync creates it: a subcategory takes a shade of its
  /// parent's colour (so the pie chart groups visually) and, without an icon
  /// of its own, the parent's icon.
  static Category categoryFromDinzo(
    String name,
    CategoryType type, {
    Category? parent,
    String? colorHex,
  }) {
    final color = parent?.color != null
        ? _shade(parent!.color!, name)
        : _parseColor(colorHex) ?? Colors.blueGrey;
    final iconCodePoint =
        subcategoryIcons[name]?.codePoint ??
        categoryIcons[name]?.codePoint ??
        parent?.iconCodePoint;
    return Category(
      name,
      categoryType: type,
      color: color,
      iconCodePoint: iconCodePoint,
      parentName: parent?.name,
    );
  }

  /// Deterministic lighter/darker variant of [base], picked by [name].
  static Color _shade(Color base, String name) {
    final step = name.codeUnits.fold<int>(0, (a, b) => a + b) % 5 - 2;
    final hsl = HSLColor.fromColor(base);
    final lightness = (hsl.lightness + step * 0.08).clamp(0.2, 0.8);
    return hsl.withLightness(lightness.toDouble()).toColor();
  }

  /// Asks the home server to fetch the Dinzo's panel, positions and
  /// connections of the current space now, and reads them again.
  static Future<void> refreshOnServer() async {
    final space = Spaces.current;
    await _onServer(
      () => ApiClient.instance!.call(space, 'trabalho.carteira', const {}),
    );
    await SpacePrefs.fill(ApiSql.forSpace(space));
  }

  static DinzoConfig loadConfig() => DinzoConfig.fromJsonString(
    PortablePrefs.getString(PreferencesKeys.dinzoConfig),
  );

  static Future<void> saveConfig(DinzoConfig config) async {
    await PortablePrefs.setString(
      PreferencesKeys.dinzoConfig,
      config.toJsonString(),
    );
  }

  /// Prefix of [Record.dinzoId] for records the app makes itself (a purchase's
  /// part paid with a caixinha, an investment buy, the food allowance). They
  /// are not Dinzo transactions.
  static const String syntheticPrefix = 'livre:';

  static bool isSynthetic(String? dinzoId) =>
      dinzoId?.startsWith(syntheticPrefix) ?? false;

  /// Renames the record's transaction in Dinzo, so its panel shows the same
  /// name, and records that both sides now agree on it. The home server
  /// does it with its key (whoever is logged in).
  static Future<void> pushTitle(Record record) async {
    await _onServer(
      () => ApiClient.instance!.call(Spaces.current, 'dinzo.renomear', {
        'id': record.dinzoId,
        'titulo': record.title,
      }),
    );
    final link = DinzoLink.fromJsonString(record.dinzoSnapshot);
    if (link != null) {
      record.dinzoSnapshot = DinzoLink(
        link.source.withTitle(record.title!),
        link.applied.withTitle(record.title!),
      ).toJsonString();
      await ServiceConfig.database.updateRecordById(record.id, record);
    }
  }

  /// Sets the record's category on its Dinzo transaction too, so Dinzo (and
  /// the next sync) agree with the change made here. The AUPP category is
  /// a Dinzo category title (the sync creates them that way); with several of
  /// the same name, the one under the same parent wins. "Sem categoria"
  /// clears it.
  static Future<void> pushCategory(Record record) async {
    final name = record.category?.name;
    await _onServer(
      () => ApiClient.instance!.call(Spaces.current, 'dinzo.categoria', {
        'id': record.dinzoId,
        'nome': name,
        'pai': record.category?.parentName,
      }),
    );
    final link = DinzoLink.fromJsonString(record.dinzoSnapshot);
    if (link != null) {
      record.dinzoSnapshot = DinzoLink(
        link.source.withCategory(name),
        link.applied.withCategory(name),
      ).toJsonString();
      await ServiceConfig.database.updateRecordById(record.id, record);
    }
  }

  /// A Dinzo edit through the home server; its refusal reads as Dinzo's.
  static Future<void> _onServer(Future<Object?> Function() call) async {
    try {
      await call();
    } on ApiError catch (e) {
      throw DinzoApiException(null, e.code, e.message);
    }
  }

  /// Deleting an imported record means "não integrar": otherwise the next
  /// sync would bring it back.
  static Future<void> ignoreDeleted(Iterable<String> dinzoIds) async {
    if (dinzoIds.isEmpty) return;
    final config = loadConfig();
    config.ignoredIds.addAll(dinzoIds);
    await saveConfig(config);
  }

  static Color? _parseColor(String? hex) {
    final digits = hex?.replaceAll('#', '').replaceAll('`', '');
    if (digits == null || digits.length != 6) return null;
    final value = int.tryParse(digits, radix: 16);
    return value == null ? null : Color(0xFF000000 | value);
  }

  /// Dinzo dates are calendar days; store them at local noon so no timezone
  /// shift can move a record to the previous or next day.
  static DateTime _utcNoon(String day) {
    final d = DateTime.parse(day);
    final location = getLocation(ServiceConfig.localTimezone);
    return tz.TZDateTime(location, d.year, d.month, d.day, 12).toUtc();
  }
}
