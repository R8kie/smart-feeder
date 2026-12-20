# BLE-протокол умной автокормушки (ESP32-S3 ↔ Flutter)

Кодировка всех сообщений: UTF-8 JSON.
Время передаётся в Unix timestamp (секунды, UTC).

## UUID сервиса и характеристик

- `SERVICE`:  `8f4e0001-6c2a-4b9d-9e1f-3a7c5d200000`
- `STATUS`:   `8f4e0002-6c2a-4b9d-9e1f-3a7c5d200000` (Read, Notify)
- `SCHEDULE`: `8f4e0003-6c2a-4b9d-9e1f-3a7c5d200000` (Read, Write)
- `COMMAND`:  `8f4e0004-6c2a-4b9d-9e1f-3a7c5d200000` (Write)
- `LOGS`:     `8f4e0005-6c2a-4b9d-9e1f-3a7c5d200000` (Read, Notify)

## 1. STATUS (`...0002`, ESP32 → телефон)

Отдаёт текущее состояние кормушки при чтении и при изменении событий.

```json
{
  "configVersion": 12,
  "bowlWeightG": 42.5,
  "vbatV": 7.84,
  "mains": true,
  "tempC": 23.4,
  "humidityPct": 38.0,
  "hopperLow": false,
  "pirMotion": false,
  "camPowered": true,
  "camEvent": "cat_detected",
  "camEventTs": 1766213100,
  "errorCode": "none",
  "lastLogId": 148
}
```

Возможные значения `errorCode`: `none`, `low_battery_motors_locked` (ниже 7,0 В), `drv8833_fault`, `auger_jam`, `tray_limit_timeout`, `scale_error`.
Возможные значения `camEvent`: `none`, `cat_detected`, `bowl_empty`, `food_present`.

## 2. SCHEDULE (`...0003`, чтение и запись)

Хранит таблицу кормлений целиком. `days` — битовая маска дней недели (бит 0 = Пн ... бит 6 = Вс; `127` = каждый день).

```json
{
  "configVersion": 13,
  "updatedAt": 1766213200,
  "quietMode": false,
  "slots": [
    {
      "id": 1,
      "enabled": true,
      "hour": 8,
      "minute": 0,
      "days": 127,
      "grams": 45,
      "slowParts": 2,
      "slowPauseSec": 180,
      "skipIfLeftoverG": 30
    }
  ]
}
```

## 3. COMMAND (`...0004`, телефон → ESP32)

В одном пакете передаётся поле `cmd` и параметры конкретной команды:

- Разовая подача корма:
```json
{ "cmd": "feed_now", "grams": 25 }
```

- Сверка встроенных часов RTC при подключении:
```json
{ "cmd": "sync_time", "unixTs": 1766213250 }
```

- Обнуление весов HX711 (пустая миска):
```json
{ "cmd": "tare_scale" }
```

- Калибровка весов по эталонному грузу (в граммах):
```json
{ "cmd": "calibrate_scale", "knownGrams": 500 }
```

- Тестовый прокрут или сохранение калибровки шнека:
```json
{ "cmd": "calibrate_auger", "runSec": 5, "measuredGrams": 32.0 }
```

- Запрос записей журнала новее указанного номера:
```json
{ "cmd": "fetch_logs", "afterLogId": 145 }
```

## 4. LOGS (`...0005`, ESP32 → телефон)

После команды `fetch_logs` плата присылает новые записи пачками по 3–5 штук (чтобы не упираться в лимит длины пакета BLE):

```json
{
  "hasMore": false,
  "items": [
    {
      "id": 146,
      "ts": 1766200000,
      "type": "scheduled_feed",
      "dispensedG": 45.0,
      "bowlBeforeG": 4.0,
      "bowlAfterG": 49.0,
      "vbatV": 7.91,
      "errorCode": "none"
    },
    {
      "id": 147,
      "ts": 1766200420,
      "type": "pet_meal",
      "dispensedG": 0.0,
      "bowlBeforeG": 49.0,
      "bowlAfterG": 11.5,
      "vbatV": 7.90,
      "errorCode": "none"
    }
  ]
}
```
