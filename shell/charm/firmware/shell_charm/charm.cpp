// Shell charm: tap to talk to the Dojo, check what it heard, read the answer.
//
// The charm records and shows. Everything else happens on the Mac: the bridge
// (shell/charm/shell_charm) relays to the Shell service, which transcribes,
// routes and answers. Audio streams over USB while you talk, so there is no
// upload wait when you stop.
//
// Advice only: nothing here can make a live change anywhere.

#include <Arduino.h>
#include <ESP_I2S.h>
#include <Wire.h>

#include <memory>
#include <vector>

#include <U8g2lib.h>  // first: switches on Unicode fonts in Arduino_GFX

#include "Adafruit_XCA9554.h"
#include "Arduino_DriveBus_Library.h"
#include "Arduino_GFX_Library.h"
#include "es8311.h"
#include "pins.h"
#include "protocol.h"

#ifndef U8G2_FONT_SECTION
#define U8G2_FONT_SECTION(name)
#endif
#include "font_body.h"
#include "font_bold.h"

static const char* kFirmware = "0.3.0";

// --- limits (same as the watch) -------------------------------------------
static const uint32_t kWarnMs = 80000;
static const uint32_t kStopMs = 90000;
static const uint32_t kLinkTimeoutMs = 6000;
static const uint32_t kPingMs = 2000;
static const uint32_t kDimMs = 120000;
static const uint8_t kBright = 200;
static const uint8_t kDim = 25;
static const int kMicGain = ES8311_MIC_GAIN_18DB;  // Waveshare's tested setting

// --- layout ----------------------------------------------------------------
static const int W = LCD_WIDTH;
static const int H = LCD_HEIGHT;
static const int kTop = 50;          // status bar
static const int kButtonsY = 364;    // button row
static const int kLine = 38;         // body line height
static const int kAscent = 28;       // baseline offset within a line
static const int kPad = 18;

static uint16_t rgb(uint8_t r, uint8_t g, uint8_t b) {
  return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
}
static const uint16_t kBlack = 0x0000;
static const uint16_t kWhite = 0xFFFF;
static const uint16_t kGrey = rgb(150, 150, 150);
static const uint16_t kDark = rgb(40, 40, 40);
static const uint16_t kDark2 = rgb(90, 90, 90);  // quiet text, e.g. the timer
static const uint16_t kRed = rgb(230, 60, 50);
static const uint16_t kAmber = rgb(245, 170, 40);
static const uint16_t kGreen = rgb(143, 179, 57);

// --- hardware ----------------------------------------------------------------
static Adafruit_XCA9554 expander;
static Arduino_DataBus* bus = nullptr;
static Arduino_OLED* panel = nullptr;
static Arduino_Canvas* canvas = nullptr;
static Arduino_GFX* g = nullptr;  // the canvas when memory allows, else the panel
static std::shared_ptr<Arduino_IIC_DriveBus> iicBus;
static std::unique_ptr<Arduino_IIC> touch;
static I2SClass i2s;
static bool boardV2 = false;

// --- link to the Mac -----------------------------------------------------------
static SemaphoreHandle_t txLock;
static charm::Parser parser;
static uint32_t lastRx = 0;
static uint32_t lastPing = 0;
static uint32_t lastHello = 0;
static bool haveRoster = false;
static String linkNote;
static bool linkOk = false;  // the bridge answers and the service is up

static void sendFrame(uint8_t type, const uint8_t* p, size_t n) {
  static uint8_t out[charm::kMaxFrame];
  xSemaphoreTake(txLock, portMAX_DELAY);
  size_t m = charm::encode(type, p, n, out);
  if (m && Serial.isConnected()) Serial.write(out, m);
  xSemaphoreGive(txLock);
}

static void sendMsg(std::initializer_list<const char*> fields) {
  String s;
  bool first = true;
  for (const char* f : fields) {
    if (!first) s += (char)charm::kSep;
    s += f;
    first = false;
  }
  sendFrame(charm::kMessage, (const uint8_t*)s.c_str(), s.length());
}

static bool bridgeAlive() { return lastRx && millis() - lastRx < kLinkTimeoutMs; }

// --- agents --------------------------------------------------------------------
struct Agent {
  String id, name;
  uint16_t color;
};
static std::vector<Agent> agents;
static int selected = 0;
static bool demo = false;

static uint16_t parseHex(const char* s) {
  if (*s == '#') s++;
  uint32_t v = strtoul(s, nullptr, 16);
  return rgb((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF);
}

static const Agent& current() {
  static Agent splinter{"splinter", "Splinter", kGreen};
  return agents.empty() ? splinter : agents[selected];
}

// Portraits arrive from the bridge after the roster (ART, then P frames, then
// ARTEND). They live only in PSRAM: the firmware itself carries no artwork.
struct Portrait {
  String id;
  uint16_t* px = nullptr;
  uint16_t* small = nullptr;  // kSmall x kSmall copy for the answer screen
  int w = 0, h = 0;
  uint32_t got = 0;
  bool ready = false;
};
static std::vector<Portrait> portraits;
static int loadingPortrait = -1;
static constexpr int kMaxPortrait = 200;
static constexpr int kSmall = 56;

static Portrait* portraitFor(const String& id) {
  for (auto& p : portraits)
    if (p.id == id) return p.ready ? &p : nullptr;
  return nullptr;
}

static void startPortrait(const String& id, int w, int h) {
  loadingPortrait = -1;
  if (w <= 0 || h <= 0 || w > kMaxPortrait || h > kMaxPortrait) return;
  int i = 0;
  for (; i < (int)portraits.size(); i++)
    if (portraits[i].id == id) break;
  if (i == (int)portraits.size()) portraits.push_back({});
  Portrait& p = portraits[i];
  if (p.px && (p.w != w || p.h != h)) {
    free(p.px);
    p.px = nullptr;
  }
  if (!p.px) p.px = (uint16_t*)ps_malloc((size_t)w * h * 2);
  if (!p.px) return;
  p.id = id;
  p.w = w;
  p.h = h;
  p.got = 0;
  p.ready = false;
  loadingPortrait = i;
}

static void portraitBytes(const uint8_t* data, size_t n) {
  if (loadingPortrait < 0 || n < 4) return;
  Portrait& p = portraits[loadingPortrait];
  uint32_t off = data[0] | (data[1] << 8) | (data[2] << 16) | ((uint32_t)data[3] << 24);
  size_t len = n - 4, size = (size_t)p.w * p.h * 2;
  if (off != p.got || off + len > size) {  // a lost frame: drop this portrait
    loadingPortrait = -1;
    return;
  }
  memcpy((uint8_t*)p.px + off, data + 4, len);
  p.got += len;
}

static void endPortrait(const String& id) {
  if (loadingPortrait < 0) return;
  Portrait& p = portraits[loadingPortrait];
  p.ready = p.id == id && p.got == (uint32_t)p.w * p.h * 2;
  loadingPortrait = -1;
  if (!p.ready) return;
  if (!p.small) p.small = (uint16_t*)ps_malloc(kSmall * kSmall * 2);
  if (p.small)  // nearest-neighbour is plenty for flat, bold art
    for (int y = 0; y < kSmall; y++)
      for (int x = 0; x < kSmall; x++)
        p.small[y * kSmall + x] = p.px[(y * p.h / kSmall) * p.w + x * p.w / kSmall];
}

static int agentIndexByName(const String& name) {
  for (size_t i = 0; i < agents.size(); i++)
    if (agents[i].name == name) return i;
  return -1;
}

static int agentIndex(const String& id) {
  for (size_t i = 0; i < agents.size(); i++)
    if (agents[i].id == id) return i;
  return -1;
}

// --- screens -------------------------------------------------------------------
enum Screen { HOME, RECORDING, SENDING, TRANSCRIBING, REVIEW, CONFLICT, WORKING, READY, FAILED };
static Screen screen = HOME;
static uint32_t screenSince = 0;
static bool dirty = true;
static uint32_t lastActivity = 0;
static bool dimmed = false;
static bool followUp = false;  // this recording continues the conversation on screen

static String transcript, workingName, workingNote, conflictId, conflictName, keepName;
static String failMsg;
static bool failRetry = false;
static String answerAgent, summary, details, gaps, provider;

struct Line {
  String text;
  const uint8_t* font;
  uint16_t color;
  int gap;  // extra space above, in pixels
};
static std::vector<Line> lines;
static int scrollPx = 0;
static int contentPx = 0;

static void go(Screen s) {
  if (s == HOME) followUp = false;
  screen = s;
  screenSince = millis();
  scrollPx = 0;
  dirty = true;
}

// --- text ----------------------------------------------------------------------
static int textWidth(const String& s, const uint8_t* font) {
  int16_t x1, y1;
  uint16_t w, h;
  g->setFont(font);
  g->getTextBounds(s.c_str(), 0, 100, &x1, &y1, &w, &h);
  return w;
}

// Word-wraps text into lines that fit `width`. Newlines start new lines.
static void wrap(const String& text, const uint8_t* font, uint16_t color, int width, int gap) {
  String line;
  bool firstLine = true;
  auto push = [&](const String& s) {
    lines.push_back({s, font, color, firstLine ? gap : 0});
    firstLine = false;
  };
  int i = 0, n = text.length();
  while (i <= n) {
    int j = i;
    while (j < n && text[j] != ' ' && text[j] != '\n') j++;
    String word = text.substring(i, j);
    String trial = line.length() ? line + " " + word : word;
    if (textWidth(trial, font) <= width || line.length() == 0) {
      if (line.length() == 0 && textWidth(word, font) > width) {
        // A single word wider than the screen: cut it by characters.
        String part;
        for (int k = 0; k < (int)word.length(); k++) {
          String next = part + word[k];
          if (textWidth(next, font) > width && part.length()) {
            push(part);
            part = "";
          }
          part += word[k];
        }
        line = part;
      } else {
        line = trial;
      }
    } else {
      push(line);
      line = word;
    }
    if (j >= n || text[j] == '\n') {
      if (line.length() || j < n) push(line);
      line = "";
    }
    i = j + 1;
  }
}

static void layout(int width) {
  contentPx = 0;
  for (auto& l : lines) contentPx += kLine + l.gap;
}

static void drawText(int x, int y, const String& s, const uint8_t* font, uint16_t color) {
  g->setFont(font);
  g->setUTF8Print(true);
  g->setTextColor(color);
  g->setTextSize(1);
  g->setCursor(x, y);
  g->print(s);
}

static void drawCentered(int y, const String& s, const uint8_t* font, uint16_t color,
                         uint8_t size = 1) {
  g->setFont(font);
  g->setUTF8Print(true);
  g->setTextSize(size);
  int w = textWidth(s, font) * size;
  g->setTextSize(size);
  g->setTextColor(color);
  g->setCursor((W - w) / 2, y);
  g->print(s);
  g->setTextSize(1);
}

// Draws the wrapped lines between top and bottom, shifted by the scroll.
static void drawLines(int top, int bottom) {
  int y = top - scrollPx;
  for (auto& l : lines) {
    y += l.gap;
    if (y + kLine > top - kLine && y < bottom) drawText(kPad, y + kAscent, l.text, l.font, l.color);
    y += kLine;
  }
  // Mask anything that slid outside the text area.
  g->fillRect(0, 0, W, top, kBlack);
  g->fillRect(0, bottom, W, H - bottom, kBlack);
  if (contentPx > bottom - top) {  // scroll bar
    int track = bottom - top;
    int bar = max(24, track * track / contentPx);
    int pos = top + (track - bar) * scrollPx / max(1, contentPx - track);
    g->fillRoundRect(W - 6, pos, 4, bar, 2, kGrey);
  }
}

// --- widgets -------------------------------------------------------------------
struct Button {
  int x, y, w, h;
  bool hit(int px, int py) const { return px >= x && px < x + w && py >= y && py < y + h; }
};
static const Button kLeft{kPad, kButtonsY + 8, 158, 68};
static const Button kRight{W - kPad - 158, kButtonsY + 8, 158, 68};
static const Button kWide{kPad, kButtonsY + 8, W - 2 * kPad, 68};

static void drawButton(const Button& b, const String& label, uint16_t fill, uint16_t text) {
  g->fillRoundRect(b.x, b.y, b.w, b.h, 22, fill);
  String s = label;
  if (textWidth(s, shell_font_bold) > b.w - 20) {
    // Shorten the base text, then add one ellipsis. ("…" is 3 bytes: adding it
    // inside the loop made the label grow, and the charm froze.)
    String base = label;
    do {
      int cut = base.length() - 1;
      while (cut > 0 && (base[cut] & 0xC0) == 0x80) cut--;  // whole UTF-8 characters
      base = base.substring(0, cut);
      s = base + "…";
    } while (base.length() > 1 && textWidth(s, shell_font_bold) > b.w - 20);
  }
  int w = textWidth(s, shell_font_bold);
  drawText(b.x + (b.w - w) / 2, b.y + b.h / 2 + 12, s, shell_font_bold, text);
}

static void statusBar() {
  drawText(kPad, 36, "Shell", shell_font_bold, kGreen);
  if (demo) drawCentered(36, "DEMO", shell_font_bold, kAmber);
  bool ok = bridgeAlive() && linkOk;
  g->fillCircle(W - kPad - 8, 26, 8, ok ? kGreen : kRed);
  String note = ok ? "Mac" : "No Mac";
  drawText(W - kPad - 24 - textWidth(note, shell_font_body), 36, note, shell_font_body, kGrey);
}

// --- drawing each screen -----------------------------------------------------------
static void drawHome() {
  const Agent& a = current();
  if (Portrait* p = portraitFor(a.id)) {
    g->draw16bitRGBBitmap(W / 2 - p->w / 2, 190 - p->h / 2, p->px, p->w, p->h);
  } else {
    g->fillCircle(W / 2, 190, 92, a.color);
    String initial = a.name.substring(0, 1);
    drawCentered(190 + 34, initial, shell_font_bold, kBlack, 3);
  }
  drawCentered(322, a.name, shell_font_bold, kWhite);
  bool ok = bridgeAlive() && linkOk;
  if (ok) {
    drawCentered(392, "Tap to talk", shell_font_body, kWhite);
    if (agents.size() > 1) drawCentered(432, "Swipe for agents", shell_font_body, kGrey);
  } else {
    String why = bridgeAlive() ? linkNote : String("Start the bridge on the Mac");
    if (!why.length()) why = "Shell service not running";
    drawCentered(392, why, shell_font_body, kAmber);
  }
}

static void drawRecording() {
  uint32_t ms = millis() - screenSince;
  bool warn = ms >= kWarnMs;
  int pulse = 70 + (int)(10 * sin(ms / 160.0));
  g->fillCircle(W / 2, 200, pulse, warn ? kAmber : kRed);
  char t[16];
  snprintf(t, sizeof t, "%lu:%02lu", (unsigned long)(ms / 60000), (unsigned long)(ms / 1000 % 60));
  drawCentered(330, t, shell_font_bold, kWhite, 2);
  drawCentered(392, warn ? "10 seconds left" : "Tap to stop", shell_font_body,
               warn ? kAmber : kWhite);
  drawCentered(432, "Swipe down to cancel", shell_font_body, kGrey);
  if (followUp) drawCentered(kTop + 34, "Follow-up for " + current().name, shell_font_body, kGrey);
}

static void drawWaiting(const String& title) {
  drawCentered(210, title, shell_font_bold, kWhite);
  int dots = (millis() / 400) % 4;
  for (int i = 0; i < 3; i++) g->fillCircle(W / 2 - 30 + i * 30, 262, 8, i < dots ? kGreen : kDark);
}

// Shorten to fit one line, cutting whole UTF-8 characters.
static String fitLine(String s, const uint8_t* font, int maxW) {
  if (textWidth(s, font) <= maxW) return s;
  while (s.length() && textWidth(s + "…", font) > maxW) {
    int n = s.length() - 1;
    while (n > 0 && (static_cast<uint8_t>(s[n]) & 0xC0) == 0x80) n--;
    s.remove(n);
  }
  return s + "…";
}

// What the agent is doing ("Checking Asana") and how long it has taken.
static void drawWorkingNote(int y) {
  if (workingNote.length())
    drawCentered(y, fitLine(workingNote, shell_font_body, W - 2 * kPad), shell_font_body, kGrey);
  uint32_t secs = (millis() - screenSince) / 1000;
  if (secs >= 3) drawCentered(y + 34, String(secs) + "s", shell_font_bold, kDark2);
}

static void drawWorking() {
  int i = agentIndexByName(workingName);
  Portrait* p = i >= 0 ? portraitFor(agents[i].id) : nullptr;
  String title = fitLine(workingName + " is thinking", shell_font_bold, W - 2 * kPad);
  if (!p) {
    drawWaiting(title);
    drawWorkingNote(312);
    return;
  }
  g->draw16bitRGBBitmap(W / 2 - p->w / 2, 72, p->px, p->w, p->h);
  drawCentered(288, title, shell_font_bold, kWhite);
  int dots = (millis() / 400) % 4;
  for (int k = 0; k < 3; k++) g->fillCircle(W / 2 - 30 + k * 30, 330, 8, k < dots ? kGreen : kDark);
  drawWorkingNote(378);
}

static void drawReview() {
  drawText(kPad, kTop + 34, followUp ? "Follow-up: check it" : "Check what I heard", shell_font_bold, kGrey);
  drawLines(kTop + 50, kButtonsY);
  drawButton(kLeft, "Discard", kDark, kWhite);
  String ask = "Ask " + current().name;
  if (textWidth(ask, shell_font_bold) > kRight.w - 20) ask = "Ask";  // the screen already names them
  drawButton(kRight, ask, current().color, kBlack);
}

static void drawConflict() {
  drawLines(kTop + 16, kButtonsY);
  int i = agentIndex(conflictId);
  drawButton(kLeft, keepName, kDark, kWhite);
  drawButton(kRight, conflictName, i >= 0 ? agents[i].color : kGreen, kBlack);
}

static void drawReady() {
  drawLines(kTop + 16, kButtonsY);
  int i = agentIndexByName(answerAgent);
  Portrait* p = i >= 0 ? portraitFor(agents[i].id) : nullptr;
  if (p && p->small && scrollPx == 0)  // beside the name, until you scroll
    g->draw16bitRGBBitmap(W - kPad - kSmall, kTop + 4, p->small, kSmall, kSmall);
  drawButton(kLeft, "Done", kDark, kWhite);
  drawButton(kRight, "Follow up", i >= 0 ? agents[i].color : kGreen, kBlack);
}

static void drawFailed() {
  drawLines(kTop + 40, kButtonsY);
  if (failRetry) {
    drawButton(kLeft, "OK", kDark, kWhite);
    drawButton(kRight, "Retry", kGreen, kBlack);
  } else {
    drawButton(kWide, "OK", kDark, kWhite);
  }
}

static void render() {
  g->fillScreen(kBlack);
  switch (screen) {
    case HOME: drawHome(); break;
    case RECORDING: drawRecording(); break;
    case SENDING: drawWaiting("Sending"); break;
    case TRANSCRIBING: drawWaiting("Transcribing"); break;
    case REVIEW: drawReview(); break;
    case CONFLICT: drawConflict(); break;
    case WORKING: drawWorking(); break;
    case READY: drawReady(); break;
    case FAILED: drawFailed(); break;
  }
  statusBar();  // last, so it sits above scrolled text
  if (canvas) canvas->flush();
}

// --- building the scrolling content ----------------------------------------------
static const int kTextW = W - 2 * kPad - 8;

static void buildReview() {
  lines.clear();
  wrap(transcript, shell_font_body, kWhite, kTextW, 0);
  layout(kTextW);
}

static void buildConflict() {
  lines.clear();
  wrap("You named " + conflictName + ".", shell_font_bold, kWhite, kTextW, 0);
  wrap("Who should answer?", shell_font_body, kGrey, kTextW, 12);
  layout(kTextW);
}

static void buildReady() {
  lines.clear();
  int i = agentIndexByName(answerAgent);
  wrap(answerAgent, shell_font_bold, i >= 0 ? agents[i].color : kGreen, kTextW, 0);
  bool pic = i >= 0 && portraitFor(agents[i].id);
  // Keep the next line clear of the small portrait beside the name.
  if (provider == "mock") wrap("MOCK REPLY, not from Claude", shell_font_body, kRed, kTextW, pic ? 12 : 0);
  wrap(summary, shell_font_bold, kWhite, kTextW, 10);
  if (details.length()) wrap(details, shell_font_body, rgb(210, 210, 210), kTextW, 14);
  if (gaps.length()) wrap("Missing: " + gaps, shell_font_body, kAmber, kTextW, 14);
  layout(kTextW);
}

static void buildFailed() {
  lines.clear();
  wrap(failMsg, shell_font_body, kWhite, kTextW, 0);
  layout(kTextW);
}

static void fail(const String& msg, bool retry) {
  failMsg = msg;
  failRetry = retry;
  buildFailed();
  go(FAILED);
}

// --- audio -------------------------------------------------------------------------
static volatile bool recording = false;

static void audioTask(void*) {
  static uint8_t buf[2048];  // 512 stereo frames = 32 ms
  for (;;) {
    if (!recording) {
      vTaskDelay(pdMS_TO_TICKS(5));
      continue;
    }
    size_t n = i2s.readBytes((char*)buf, sizeof buf);
    if (n && recording) sendFrame(charm::kAudio, buf, n);
  }
}

static void chime() {
  static int16_t tone[2 * 2400];  // 150 ms stereo
  digitalWrite(SPEAKER_AMP, HIGH);
  for (int note = 0; note < 2; note++) {
    float f = note ? 1318.5f : 880.0f;
    for (int i = 0; i < 2400 / 2; i++) {
      float env = 1.0f - (float)i / 1200.0f;
      int16_t v = (int16_t)(5000 * env * sinf(2 * PI * f * i / 16000.0f));
      tone[2 * i] = tone[2 * i + 1] = v;
    }
    i2s.write((const uint8_t*)tone, 2400 / 2 * 4);
  }
  delay(200);
  digitalWrite(SPEAKER_AMP, LOW);
}

static bool codecInit() {
  es8311_handle_t es = es8311_create(0, ES8311_ADDRRES_0);
  if (!es) return false;
  const es8311_clock_config_t clk = {
      .mclk_inverted = false,
      .sclk_inverted = false,
      .mclk_from_mclk_pin = true,
      .mclk_frequency = 16000 * 256,
      .sample_frequency = 16000,
  };
  if (es8311_init(es, &clk, ES8311_RESOLUTION_16, ES8311_RESOLUTION_16) != ESP_OK) return false;
  es8311_sample_frequency_config(es, clk.mclk_frequency, clk.sample_frequency);
  es8311_microphone_config(es, false);
  es8311_voice_volume_set(es, 70, nullptr);
  es8311_microphone_gain_set(es, (es8311_mic_gain_t)kMicGain);
  return true;
}

static void startRecording() {
  if (!(bridgeAlive() && linkOk)) return;
  sendMsg({"REC", current().id.c_str(), followUp ? "1" : "0"});
  recording = true;
  go(RECORDING);
}

static void stopRecording(bool cancel) {
  recording = false;
  delay(40);  // let the last audio frame go out first
  if (cancel) {
    sendMsg({"CANCEL"});
    go(HOME);
  } else {
    sendMsg({"STOP", "0"});
    go(SENDING);
  }
}

// --- messages from the Mac -----------------------------------------------------------
static void onMessage(uint8_t* payload, size_t n) {
  char* f[64];
  int c = charm::split(payload, n, f, 64);
  String cmd = f[0];
  if (cmd == "ROSTER" && c >= 2) {
    String keep = current().id;
    demo = String(f[1]) == "1";
    agents.clear();
    for (int i = 2; i + 2 < c; i += 3)
      agents.push_back({f[i], f[i + 1], parseHex(f[i + 2])});
    int k = agentIndex(keep);
    selected = k >= 0 ? k : 0;
    haveRoster = true;
    dirty = true;
  } else if (cmd == "ART" && c >= 4) {
    startPortrait(f[1], atoi(f[2]), atoi(f[3]));
    sendMsg({"ARTNEXT"});  // the bridge sends one frame per ask, so USB never overflows
  } else if (cmd == "ARTEND" && c >= 2) {
    endPortrait(f[1]);
    if (screen == HOME && current().id == f[1]) dirty = true;
    sendMsg({"ARTNEXT"});
  } else if (cmd == "LINK" && c >= 2) {
    linkOk = String(f[1]) == "ok";
    linkNote = c >= 3 ? f[2] : "";
    dirty = true;
  } else if (cmd == "PHASE" && c >= 2) {
    String p = f[1];
    if (p == "idle") {
      go(HOME);
    } else if (p == "sending") {
      go(SENDING);
    } else if (p == "transcribing") {
      go(TRANSCRIBING);
    } else if (p == "review" && c >= 3) {
      transcript = f[2];
      buildReview();
      go(REVIEW);
    } else if (p == "conflict" && c >= 5) {
      conflictId = f[2];
      conflictName = f[3];
      keepName = String("Keep ") + f[4];
      buildConflict();
      go(CONFLICT);
    } else if (p == "working") {
      workingName = c >= 3 ? f[2] : current().name.c_str();
      String note = c >= 4 ? f[3] : "";
      if (screen == WORKING) {  // a progress update: keep the timer running
        if (note.length()) workingNote = note;
        dirty = true;
      } else {
        workingNote = note;
        go(WORKING);
      }
    } else if (p == "ready" && c >= 7) {
      answerAgent = f[2];
      summary = f[3];
      details = f[4];
      gaps = f[5];
      provider = f[6];
      buildReady();
      go(READY);
      chime();
    } else if (p == "failed" && c >= 4) {
      fail(f[2], String(f[3]) == "1");
    }
  }
}

static void pumpSerial() {
  while (Serial.available()) {
    int b = Serial.read();
    if (b < 0) break;
    if (parser.feed((uint8_t)b)) {
      lastRx = millis();
      auto& fr = const_cast<charm::Frame&>(parser.frame());
      if (fr.type == charm::kMessage) onMessage(fr.payload, fr.length);
      else if (fr.type == charm::kPicture) {
        portraitBytes(fr.payload, fr.length);
        sendMsg({"ARTNEXT"});
      }
    }
  }
}

// --- touch ---------------------------------------------------------------------------
struct TouchState {
  bool down = false, dragging = false;
  int x0 = 0, y0 = 0, x = 0, y = 0, scroll0 = 0;
} ts;

static bool readTouch(int& x, int& y) {
  if (!touch) return false;
  int n = (int)touch->IIC_Read_Device_Value(
      Arduino_IIC_Touch::Value_Information::TOUCH_FINGER_NUMBER);
  if (n <= 0) return false;
  x = (int)touch->IIC_Read_Device_Value(Arduino_IIC_Touch::Value_Information::TOUCH_COORDINATE_X);
  y = (int)touch->IIC_Read_Device_Value(Arduino_IIC_Touch::Value_Information::TOUCH_COORDINATE_Y);
  return true;
}

static bool scrollable() {
  return screen == REVIEW || screen == READY || screen == FAILED || screen == CONFLICT;
}

static int maxScroll() {
  int area = kButtonsY - (screen == REVIEW ? kTop + 50 : kTop + 16);
  return max(0, contentPx - area + 12);
}

static void onTap(int x, int y) {
  switch (screen) {
    case HOME:
      startRecording();
      break;
    case RECORDING:
      stopRecording(false);
      break;
    case REVIEW:
      if (kLeft.hit(x, y)) {
        sendMsg({"DISCARD"});
        go(HOME);
      } else if (kRight.hit(x, y)) {
        sendMsg({"ASK", current().id.c_str(), "0"});
        workingName = current().name;
        workingNote = "";
        go(WORKING);
      }
      break;
    case CONFLICT:
      if (kLeft.hit(x, y)) {
        sendMsg({"ASK", current().id.c_str(), "1"});
        workingName = current().name;
        workingNote = "";
        go(WORKING);
      } else if (kRight.hit(x, y)) {
        int i = agentIndex(conflictId);
        if (i >= 0) selected = i;
        sendMsg({"ASK", conflictId.c_str(), "1"});
        workingName = conflictName;
        workingNote = "";
        go(WORKING);
      }
      break;
    case READY:
      if (kLeft.hit(x, y)) {
        followUp = false;
        sendMsg({"DONE"});
        go(HOME);
      } else if (kRight.hit(x, y)) {
        int i = agentIndexByName(answerAgent);  // follow up with whoever answered
        if (i >= 0) selected = i;
        followUp = true;
        startRecording();
      }
      break;
    case FAILED:
      if (failRetry && kRight.hit(x, y)) {
        sendMsg({"RETRY"});
        go(SENDING);
      } else if ((failRetry && kLeft.hit(x, y)) || (!failRetry && kWide.hit(x, y))) {
        sendMsg({"DISCARD"});
        go(HOME);
      }
      break;
    default:
      break;
  }
}

static void onSwipe(int dx, int dy) {
  if (screen == HOME && abs(dx) > abs(dy) && !agents.empty()) {
    int n = agents.size();
    selected = (selected + (dx < 0 ? 1 : n - 1)) % n;
    dirty = true;
  } else if (screen == RECORDING && dy > 0 && dy > abs(dx)) {
    stopRecording(true);
  }
}

static void pollTouch() {
  int x, y;
  bool now = readTouch(x, y);
  if (now) {
    lastActivity = millis();
    if (dimmed) {  // the first touch only wakes the screen
      dimmed = false;
      panel->setBrightness(kBright);
      ts.down = true;
      ts.dragging = true;  // swallow this touch
      return;
    }
    if (!ts.down) {
      ts = {};
      ts.down = true;
      ts.x0 = ts.x = x;
      ts.y0 = ts.y = y;
      ts.scroll0 = scrollPx;
      return;
    }
    ts.x = x;
    ts.y = y;
    if (scrollable() && abs(y - ts.y0) > 14 && abs(y - ts.y0) > abs(x - ts.x0)) {
      ts.dragging = true;
      int s = constrain(ts.scroll0 + (ts.y0 - y), 0, maxScroll());
      if (s != scrollPx) {
        scrollPx = s;
        dirty = true;
      }
    }
  } else if (ts.down) {
    ts.down = false;
    if (ts.dragging) return;
    int dx = ts.x - ts.x0, dy = ts.y - ts.y0;
    if (abs(dx) > 70 || abs(dy) > 70) {
      onSwipe(dx, dy);
    } else {
      onTap(ts.x0, ts.y0);
    }
  }
}

// --- setup and loop --------------------------------------------------------------------
static bool probe(uint8_t addr) {
  Wire.beginTransmission(addr);
  return Wire.endTransmission() == 0;
}

void setup() {
  Serial.setRxBufferSize(16384);
  Serial.setTxBufferSize(16384);
  Serial.begin(115200);
  Serial.setTxTimeoutMs(20);  // never stall the charm when no Mac is reading
  txLock = xSemaphoreCreateMutex();

  pinMode(SPEAKER_AMP, OUTPUT);
  digitalWrite(SPEAKER_AMP, LOW);

  Wire.begin(IIC_SDA, IIC_SCL);
  if (expander.begin(EXPANDER_ADDR)) {  // power-cycles the panel and touch
    for (int p = 0; p < 3; p++) expander.pinMode(p, OUTPUT);
    for (int p = 0; p < 3; p++) expander.digitalWrite(p, LOW);
    delay(20);
    for (int p = 0; p < 3; p++) expander.digitalWrite(p, HIGH);
    delay(60);
  }

  // V2 boards answer at the CST816 address; V1 at the FT3168 address.
  boardV2 = !probe(TOUCH_ADDR_V1) && probe(TOUCH_ADDR_V2);
  bus = new Arduino_ESP32QSPI(LCD_CS, LCD_SCLK, LCD_SDIO0, LCD_SDIO1, LCD_SDIO2, LCD_SDIO3);
  if (boardV2) {
    panel = new Arduino_CO5300(bus, GFX_NOT_DEFINED, 0, W, H, 16, 0, 0, 0);
  } else {
    panel = new Arduino_SH8601(bus, GFX_NOT_DEFINED, 0, W, H);
  }
  iicBus = std::make_shared<Arduino_HWIIC>(IIC_SDA, IIC_SCL, &Wire);
  if (boardV2) {
    touch.reset(new Arduino_CST816x(iicBus, TOUCH_ADDR_V2, DRIVEBUS_DEFAULT_VALUE, TP_INT));
  } else {
    touch.reset(new Arduino_FT3x68(iicBus, TOUCH_ADDR_V1, DRIVEBUS_DEFAULT_VALUE, TP_INT));
  }
  for (int i = 0; i < 3 && !touch->begin(); i++) delay(200);

  canvas = new Arduino_Canvas(W, H, panel);
  if (canvas->begin()) {
    g = canvas;
  } else {  // no room for a frame buffer: draw straight to the panel
    delete canvas;
    canvas = nullptr;
    panel->begin();
    g = panel;
  }
  panel->setBrightness(kBright);

  i2s.setPins(I2S_BCK_IO, I2S_WS_IO, I2S_DO_IO, I2S_DI_IO, I2S_MCK_IO);
  bool audioOk = i2s.begin(I2S_MODE_STD, 16000, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO,
                           I2S_STD_SLOT_BOTH) &&
                 codecInit();
  xTaskCreatePinnedToCore(audioTask, "audio", 4096, nullptr, 5, nullptr, 0);

  lastActivity = millis();
  render();
  if (!audioOk) fail("The microphone didn't start. Unplug the charm and plug it in again.", false);
  sendMsg({"HELLO", kFirmware, boardV2 ? "v2" : "v1"});
  lastHello = millis();
}

void loop() {
  pumpSerial();
  pollTouch();
  uint32_t now = millis();

  if (now - lastPing > kPingMs) {
    lastPing = now;
    sendMsg({"PING"});
  }
  if (!haveRoster && now - lastHello > 3000) {
    lastHello = now;
    sendMsg({"HELLO", kFirmware, boardV2 ? "v2" : "v1"});
  }
  static bool wasAlive = false;
  bool alive = bridgeAlive();
  if (alive != wasAlive) {
    wasAlive = alive;
    if (!alive) haveRoster = false;  // ask for the roster again when the bridge returns
    dirty = true;
  }

  if (screen == RECORDING) {
    if (now - screenSince >= kStopMs) {
      stopRecording(false);
    } else if (!alive) {
      recording = false;
      fail("Lost the Mac while recording. Check the cable and the bridge.", false);
    }
    dirty = true;  // timer and pulse
  }
  if (screen == SENDING || screen == TRANSCRIBING || screen == WORKING) {
    dirty = true;  // dots
    if (!alive && now - screenSince > kLinkTimeoutMs)
      fail("Lost the Mac. Check the cable and the bridge, then try again.", false);
  }

  if (!dimmed && screen == HOME && now - lastActivity > kDimMs) {
    dimmed = true;
    panel->setBrightness(kDim);  // spare the AMOLED
  }
  if (screen != HOME) lastActivity = max(lastActivity, screenSince);

  static uint32_t lastDraw = 0;
  if (dirty && now - lastDraw > 33) {
    dirty = false;
    lastDraw = now;
    render();
  }
  delay(5);
}
