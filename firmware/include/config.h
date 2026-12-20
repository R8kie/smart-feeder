#pragma once

// BLE UUID (должны совпадать с FeederUuids в app/lib/main.dart)
#define FEEDER_SERVICE_UUID       "8f4e0001-6c2a-4b9d-9e1f-3a7c5d200000"
#define FEEDER_CHAR_STATUS_UUID   "8f4e0002-6c2a-4b9d-9e1f-3a7c5d200000"
#define FEEDER_CHAR_SCHEDULE_UUID "8f4e0003-6c2a-4b9d-9e1f-3a7c5d200000"
#define FEEDER_CHAR_COMMAND_UUID  "8f4e0004-6c2a-4b9d-9e1f-3a7c5d200000"
#define FEEDER_CHAR_LOGS_UUID     "8f4e0005-6c2a-4b9d-9e1f-3a7c5d200000"

// Питание и пороги 2S Li-Ion
#define PIN_VBAT_ADC       1      // делитель 20k / 10k -> коэффициент 3.0
#define PIN_MAINS_ADC      2      // делитель 30k / 10k -> коэффициент 4.0
#define VBAT_DIVIDER       3.0f
#define MAINS_DIVIDER      4.0f
#define VBAT_MOTOR_LOCK_V  7.0f
#define VBAT_DEEP_SLEEP_V  6.8f

// Датчики и индикация на основном ESP32-S3-N16R8
#define PIN_HX711_DT       4
#define PIN_HX711_SCK      5
#define PIN_DHT22_DATA     6
#define PIN_MCP_INTA       7
#define PIN_BUZZER         15
#define PIN_RGB_R          14     // общий катод, резисторы 330 Ом
#define PIN_RGB_G          39
#define PIN_RGB_B          8

// Моторы через DRV8833 (STBY управляется через MCP23017 GPB3)
#define PIN_M1_AIN1        16
#define PIN_M1_AIN2        17
#define PIN_M2_BIN1        18
#define PIN_M2_BIN2        47

// Шина I2C (MCP23017 по адресу 0x20)
#define PIN_I2C_SDA        41
#define PIN_I2C_SCL        42
#define MCP23017_ADDR      0x20

// Порт A MCP23017: клавиатура 4x4 (GPA7 только выход!)
// C1..C4 -> GPA0..GPA3 (INPUT_PULLUP), R1..R4 -> GPA4..GPA7 (OUTPUT)
#define MCP_PORTB_SW1      0      // GPB0: концевик 1 (на GND)
#define MCP_PORTB_SW2      1      // GPB1: концевик 2 (на GND)
#define MCP_PORTB_PIR      2      // GPB2: HW-416-B OUT
#define MCP_PORTB_DRV_SLP  3      // GPB3: DRV8833 STBY (HIGH = активен)
#define MCP_PORTB_LEVEL    4      // GPB4: ИК-датчик уровня корма

// Дисплей TFT 2.8" ILI9341 + SD-карта (TFT_RST сидит на общем RST платы)
#define PIN_TFT_CS         10
#define PIN_TFT_DC         9
#define PIN_TFT_RST        -1
#define PIN_TFT_MOSI       11
#define PIN_TFT_SCK        12
#define PIN_TFT_MISO       13
#define PIN_TFT_LED        21
#define PIN_TFT_SD_CS      40
