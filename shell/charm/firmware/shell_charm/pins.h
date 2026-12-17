// Waveshare ESP32-S3-Touch-AMOLED-1.8 (V1: SH8601 + FT3168, V2: CO5300 + CST816).
// Pin numbers from Waveshare's published examples; both versions share them.
#pragma once

#define LCD_SDIO0 4
#define LCD_SDIO1 5
#define LCD_SDIO2 6
#define LCD_SDIO3 7
#define LCD_SCLK 11
#define LCD_CS 12
#define LCD_WIDTH 368
#define LCD_HEIGHT 448

#define IIC_SDA 15
#define IIC_SCL 14
#define TP_INT 21

#define EXPANDER_ADDR 0x20
#define TOUCH_ADDR_V1 0x38  // FT3168
#define TOUCH_ADDR_V2 0x15  // CST816

// ES8311 codec over I2S. Data out goes to the speaker, data in comes from the mic.
#define I2S_MCK_IO 16
#define I2S_BCK_IO 9
#define I2S_WS_IO 45
#define I2S_DO_IO 8
#define I2S_DI_IO 10
#define SPEAKER_AMP 46
