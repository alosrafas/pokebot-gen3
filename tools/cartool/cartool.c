/* PokéBot Epilogue Operator helper. Built against the upstream Epilogue Operator SDK
   (https://github.com/epilogue-co/operator-sdk-c). See LICENSE.operator-sdk for the SDK
   licence terms and THIRD_PARTY_NOTICES.md for project credits. */

#include <opsdk.h>

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "portable.h"

#define CARTOOL_COMPAT_VERSION "1.0"

static volatile sig_atomic_t cancelled;

static void on_sigint(int sig) {
  (void)sig;
  cancelled = 1;
}

static void usage(FILE *out) {
  fputs("usage:\n"
        "  cartool --version                   show the helper version\n"
        "  cartool info [--json] [PORT]        show device and cartridge info\n"
        "  cartool rom  OUTPUT.rom [PORT]      back up the cartridge ROM\n"
        "  cartool save OUTPUT.sav [PORT]      back up the save file\n"
        "  cartool write-save INPUT.sav [PORT] write a save file to the cartridge\n"
        "  cartool rtc  [PORT]                 read the cartridge RTC\n"
        "\n"
        "PORT is optional; without it the first Operator is used.\n",
        out);
}

static const char *platform_name(opsdk_platform_t p) {
  switch (p) {
  case OPSDK_PLATFORM_GB: return "Game Boy / Color";
  case OPSDK_PLATFORM_GBA: return "Game Boy Advance";
  case OPSDK_PLATFORM_SNES: return "Super Nintendo";
  case OPSDK_PLATFORM_N64: return "Nintendo 64";
  case OPSDK_PLATFORM_EMPTY: return "Empty";
  default: return "Unknown";
  }
}

static const char *platform_code(opsdk_platform_t p) {
  switch (p) {
  case OPSDK_PLATFORM_GB: return "GB";
  case OPSDK_PLATFORM_GBA: return "GBA";
  case OPSDK_PLATFORM_SNES: return "SNES";
  case OPSDK_PLATFORM_N64: return "N64";
  case OPSDK_PLATFORM_EMPTY: return "EMPTY";
  default: return "UNKNOWN";
  }
}

static void print_json_string(const char *s) {
  putchar('"');
  for (; *s; s++) {
    unsigned char c = (unsigned char)*s;
    switch (c) {
    case '"': fputs("\\\"", stdout); break;
    case '\\': fputs("\\\\", stdout); break;
    case '\b': fputs("\\b", stdout); break;
    case '\f': fputs("\\f", stdout); break;
    case '\n': fputs("\\n", stdout); break;
    case '\r': fputs("\\r", stdout); break;
    case '\t': fputs("\\t", stdout); break;
    default:
      if (c < 0x20) printf("\\u%04X", c);
      else putchar(c);
    }
  }
  putchar('"');
}

static const char *no_sdk_message(void) {
  return "This Operator's firmware has no SDK support. Update it.\n";
}

static int open_device(opsdk_t **dev, const char *port) {
  int rc = opsdk_open(dev, port);
  if (rc == OPSDK_UNKNOWN_COMMAND) {
    fputs(no_sdk_message(), stderr);
  } else if (rc == OPSDK_E_NO_DEVICE) {
    fprintf(stderr, "No Operator found. Is it plugged in? Pass the port path to skip auto-detection.\n");
  } else if (rc != OPSDK_OK) {
    fprintf(stderr, "open: %s\n", opsdk_strerror(rc));
  }
  return rc;
}

static void format_title(const uint8_t *p, size_t n, char *out, size_t out_size) {
  size_t len = 0;
  for (size_t i = 0; i < n && len + 1 < out_size; i++) {
    uint8_t c = p[i];
    if (c == 0) break;
    out[len++] = (c >= 0x20 && c <= 0x7E) ? (char)c : '.';
  }
  while (len > 0 && out[len - 1] == ' ') len--;
  out[len] = '\0';
}

static const char *gb_cart_type(uint8_t t) {
  switch (t) {
  case 0x00: return "ROM ONLY";
  case 0x01: return "MBC1";
  case 0x02: return "MBC1+RAM";
  case 0x03: return "MBC1+RAM+BATTERY";
  case 0x05: return "MBC2";
  case 0x06: return "MBC2+BATTERY";
  case 0x08: return "ROM+RAM";
  case 0x09: return "ROM+RAM+BATTERY";
  case 0x0B: return "MMM01";
  case 0x0C: return "MMM01+RAM";
  case 0x0D: return "MMM01+RAM+BATTERY";
  case 0x0F: return "MBC3+TIMER+BATTERY";
  case 0x10: return "MBC3+TIMER+RAM+BATTERY";
  case 0x11: return "MBC3";
  case 0x12: return "MBC3+RAM";
  case 0x13: return "MBC3+RAM+BATTERY";
  case 0x19: return "MBC5";
  case 0x1A: return "MBC5+RAM";
  case 0x1B: return "MBC5+RAM+BATTERY";
  case 0x1C: return "MBC5+RUMBLE";
  case 0x1D: return "MBC5+RUMBLE+RAM";
  case 0x1E: return "MBC5+RUMBLE+RAM+BATTERY";
  case 0x20: return "MBC6";
  case 0x22: return "MBC7+SENSOR+RUMBLE+RAM+BATTERY";
  case 0xFC: return "POCKET CAMERA";
  case 0xFD: return "BANDAI TAMA5";
  case 0xFE: return "HuC3";
  case 0xFF: return "HuC1+RAM+BATTERY";
  default: return NULL;
  }
}

static uint32_t gb_rom_size(uint8_t code) {
  if (code <= 8) return 32768u << code;
  return 0;
}

static void print_gb_header(const uint8_t *rom) {
  char title[32];
  format_title(&rom[0x134], 16, title, sizeof(title));
  uint8_t type = rom[0x147];
  const char *name = gb_cart_type(type);
  printf("  ROM title:  %s\n", title[0] ? title : "(none)");
  if (name) {
    printf("  Cartridge:  0x%02X %s\n", type, name);
  } else {
    printf("  Cartridge:  0x%02X\n", type);
  }
  uint32_t rom_size = gb_rom_size(rom[0x148]);
  if (rom_size) printf("  Header ROM size code 0x%02X (%u B)\n", rom[0x148], rom_size);
  else printf("  Header ROM size code 0x%02X\n", rom[0x148]);
  static const uint32_t ram_sizes[] = {0, 2048, 8192, 32768, 131072, 65536};
  uint8_t ram_code = rom[0x149];
  if (ram_code < sizeof(ram_sizes) / sizeof(ram_sizes[0]))
    printf("  Header RAM size: %u B\n", ram_sizes[ram_code]);
  printf("  Header checksum byte: 0x%02X\n", rom[0x14D]);
}

static void print_gba_header(const uint8_t *rom) {
  char title[32], code[8], maker[8];
  format_title(&rom[0xA0], 12, title, sizeof(title));
  format_title(&rom[0xAC], 4, code, sizeof(code));
  format_title(&rom[0xB0], 2, maker, sizeof(maker));
  printf("  ROM title:  %s\n", title[0] ? title : "(none)");
  printf("  Game code:  %s, maker: %s\n", code[0] ? code : "(none)",
         maker[0] ? maker : "(none)");
  printf("  Fixed byte: 0x%02X (expected 0x96)\n", rom[0xB2]);
}

static int print_snes_header(opsdk_t *dev, const opsdk_cart_t *cart) {
  if (cart->rom_size < 0x8000) return OPSDK_OK;
  uint8_t block[OPSDK_ALIGN];
  int rc = opsdk_rom_read(dev, cart, 0x7E00, sizeof(block), block, NULL, NULL);
  if (rc != OPSDK_OK) return rc;
  char title[32];
  format_title(&block[0x1C0], 21, title, sizeof(title));
  uint16_t checksum = (uint16_t)(block[0x1DE] | (uint16_t)block[0x1DF] << 8);
  uint16_t complement = (uint16_t)(block[0x1DC] | (uint16_t)block[0x1DD] << 8);
  printf("  ROM title:  %s\n", title[0] ? title : "(none)");
  printf("  Header checksum: 0x%04X (complement 0x%04X, %s)\n", checksum, complement,
         (uint16_t)(checksum ^ complement) == 0xFFFF ? "valid" : "mismatch");
  return OPSDK_OK;
}

static void print_n64_header(const uint8_t *rom, uint32_t size) {
  if (size < 0x40) return;
  uint32_t magic = ((uint32_t)rom[0] << 24) | ((uint32_t)rom[1] << 16) |
                   ((uint32_t)rom[2] << 8) | (uint32_t)rom[3];
  printf("  Header magic: %08X", magic);
  if (magic == 0x80371240u) {
    char title[32];
    format_title(&rom[0x20], 20, title, sizeof(title));
    printf(" (big-endian .z64)\n");
    printf("  ROM title:  %s\n", title[0] ? title : "(none)");
    printf("  Cartridge ID: %02X%02X, country %u, version %u\n", rom[0x3C], rom[0x3D],
           (unsigned)rom[0x3E], (unsigned)rom[0x3F]);
  } else if (magic == 0x37804012u) {
    printf(" (byte-swapped .v64)\n");
  } else if (magic == 0x40123780u) {
    printf(" (little-endian .n64)\n");
  } else {
    putchar('\n');
  }
}

static void print_rom_header(opsdk_t *dev, const opsdk_cart_t *cart) {
  uint8_t first[OPSDK_ALIGN];
  if (cart->rom_size < OPSDK_ALIGN) {
    puts("  ROM header: (ROM is smaller than one read block)");
    return;
  }
  int rc = opsdk_rom_read(dev, cart, 0, sizeof(first), first, NULL, NULL);
  if (rc != OPSDK_OK) {
    printf("  ROM header: could not read (%s)\n", opsdk_strerror(rc));
    return;
  }
  switch (cart->platform) {
  case OPSDK_PLATFORM_GB: print_gb_header(first); break;
  case OPSDK_PLATFORM_GBA: print_gba_header(first); break;
  case OPSDK_PLATFORM_SNES:
    rc = print_snes_header(dev, cart);
    if (rc != OPSDK_OK) printf("  ROM header: could not read (%s)\n", opsdk_strerror(rc));
    break;
  case OPSDK_PLATFORM_N64: print_n64_header(first, cart->rom_size); break;
  default: break;
  }
}

static void print_info_json(const opsdk_info_t *info, const opsdk_cart_t *cart, bool cart_ok) {
  fputs("{\n  \"device\": {\n    \"serial\": ", stdout);
  print_json_string(info->serial);
  printf(",\n    \"protocol_version\": %u,\n    \"device_id\": %u,\n    \"board_revision\": %u,\n",
         info->protocol_version, info->device_id, info->board_revision);
  printf("    \"app_version\": [%u, %u, %u],\n    \"sys_version\": [%u, %u, %u],\n",
         info->app_version[0], info->app_version[1], info->app_version[2], info->sys_version[0],
         info->sys_version[1], info->sys_version[2]);
  printf("    \"session_idle_timeout_s\": %u,\n    \"capabilities\": %u,\n",
         info->session_idle_timeout_s, info->capabilities);
  printf("    \"ops\": {\n"
         "      \"rom_read\": %s,\n"
         "      \"rom_crc32\": %s,\n"
         "      \"save_read\": %s,\n"
         "      \"save_crc32\": %s,\n"
         "      \"save_write\": %s,\n"
         "      \"rtc_read\": %s,\n"
         "      \"rtc_write\": %s,\n"
         "      \"led_set\": %s,\n"
         "      \"camera_start\": %s,\n"
         "      \"sensor_read\": %s,\n"
         "      \"rumble_set\": %s\n"
         "    }\n  },\n  \"cartridge\": ",
         opsdk_has(info, OPSDK_OP_ROM_READ) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_ROM_CRC32) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_SAVE_READ) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_SAVE_CRC32) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_SAVE_WRITE) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_RTC_READ) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_RTC_WRITE) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_LED_SET) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_CAMERA_START) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_SENSOR_READ) ? "true" : "false",
         opsdk_has(info, OPSDK_OP_RUMBLE_SET) ? "true" : "false");
  if (!cart_ok || !cart->header_valid) {
    fputs("null\n}\n", stdout);
    return;
  }
  printf("{\n    \"platform\": ");
  print_json_string(platform_code(cart->platform));
  printf(",\n    \"platform_id\": %u,\n    \"platform_name\": ", (unsigned)cart->platform);
  print_json_string(platform_name(cart->platform));
  printf(",\n    \"type_byte\": %u,\n    \"flashcart\": %s,\n    \"counterfeit\": %s,\n",
         cart->type_byte, cart->flashcart ? "true" : "false",
         cart->counterfeit ? "true" : "false");
  printf("    \"header_valid\": %s,\n    \"checksum_valid\": %s,\n",
         cart->header_valid ? "true" : "false", cart->checksum_valid ? "true" : "false");
  printf("    \"rom_size\": %u,\n    \"save_size\": %u,\n    \"save_chip_type\": %u,\n"
         "    \"save_chip\": %u,\n    \"revision\": %u,\n    \"region\": %u\n  }\n}\n",
         cart->rom_size, cart->save_size, cart->save_chip_type, cart->save_chip, cart->revision,
         cart->region);
}

static int cmd_info(const char *port, bool json) {
  opsdk_t *dev = NULL;
  int rc = open_device(&dev, port);
  if (rc != OPSDK_OK) return 1;

  opsdk_info_t info;
  rc = opsdk_get_info(dev, &info);
  if (rc == OPSDK_UNKNOWN_COMMAND) {
    fputs(no_sdk_message(), stderr);
  } else if (rc == OPSDK_OK) {
    opsdk_cart_t cart;
    memset(&cart, 0, sizeof(cart));
    int cart_rc = opsdk_cart_status(dev, &cart);
    if (cart_rc != OPSDK_OK) {
      rc = cart_rc;
    } else if (json) {
      print_info_json(&info, &cart, true);
    } else {
      printf("Operator %s\n", info.serial);
      printf("  Firmware %u.%u.%u, system %u.%u.%u\n", info.app_version[0], info.app_version[1],
             info.app_version[2], info.sys_version[0], info.sys_version[1], info.sys_version[2]);
      printf("  SDK protocol %u, device ID %u, board rev %u\n", info.protocol_version,
             info.device_id, info.board_revision);
      printf("  Session idle timeout: %u s\n", info.session_idle_timeout_s);
      printf("  Capabilities: save write %s, RTC %s, camera %s\n",
             opsdk_has(&info, OPSDK_OP_SAVE_WRITE) ? "yes" : "no",
             opsdk_has(&info, OPSDK_OP_RTC_READ) ? "yes" : "no",
             opsdk_has(&info, OPSDK_OP_CAMERA_START) ? "yes" : "no");
      if (!cart.header_valid) {
        puts("No readable cartridge. Insert one or reseat it.");
      } else {
        printf("Cartridge: %s\n", platform_name(cart.platform));
        printf("  Type byte 0x%02X, revision %u, region %u\n", cart.type_byte, cart.revision,
               cart.region);
        printf("  ROM size %u B, save size %u B\n", cart.rom_size, cart.save_size);
        printf("  Save chip type 0x%02X (protocol chip 0x%02X)\n", cart.save_chip_type,
               cart.save_chip);
        printf("  Header %s, checksum %s\n", cart.header_valid ? "valid" : "invalid",
               cart.checksum_valid ? "valid" : "invalid");
        if (cart.flashcart) puts("  Flagged as a flashcart (writes are refused).");
        if (cart.counterfeit) puts("  Flagged as counterfeit (writes are refused).");
        print_rom_header(dev, &cart);
      }
    }
  }
  if (rc != OPSDK_OK) fprintf(stderr, "Operator error: %s (%d)\n", opsdk_strerror(rc), rc);
  opsdk_close(dev);
  return rc == OPSDK_OK ? 0 : 1;
}

typedef struct {
  const char *label;
  unsigned last_pct;
} progress_ctx_t;

static bool show_progress(uint32_t done, uint32_t total, void *user) {
  progress_ctx_t *ctx = user;
  unsigned pct = total ? (unsigned)(((uint64_t)done * 100u) / total) : 100u;
  if (pct != ctx->last_pct || done == total) {
    ctx->last_pct = pct;
    fprintf(stderr, "\r%s %u/%u B (%u%%)", ctx->label, done, total, pct);
  }
  return !cancelled;
}

static bool file_exists(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return false;
  fclose(f);
  return true;
}

static bool write_new_file(const char *path, const uint8_t *data, size_t size) {
  FILE *f = portable_create_new(path);
  if (!f) return false;
  bool ok = fwrite(data, 1, size, f) == size;
  if (fclose(f) != 0) ok = false;
  if (!ok) remove(path);
  return ok;
}

static int require_cart(opsdk_t *dev, opsdk_cart_t *cart) {
  int rc = opsdk_cart_status(dev, cart);
  if (rc != OPSDK_OK) {
    fprintf(stderr, "Operator error: %s (%d)\n", opsdk_strerror(rc), rc);
    return rc;
  }
  if (!cart->header_valid) {
    fputs("No readable cartridge. Insert one or reseat it.\n", stderr);
    return OPSDK_E_ARGUMENT;
  }
  return OPSDK_OK;
}

static int cmd_rom(const char *out_path, const char *port) {
  opsdk_t *dev = NULL;
  int rc = open_device(&dev, port);
  if (rc != OPSDK_OK) return 1;
  signal(SIGINT, on_sigint);

  opsdk_info_t info;
  if ((rc = opsdk_get_info(dev, &info)) != OPSDK_OK) {
    if (rc == OPSDK_UNKNOWN_COMMAND) fputs(no_sdk_message(), stderr);
    else fprintf(stderr, "Operator error: %s (%d)\n", opsdk_strerror(rc), rc);
    opsdk_close(dev);
    return 1;
  }
  if (!opsdk_has(&info, OPSDK_OP_ROM_READ)) {
    fputs("This firmware cannot read ROMs.\n", stderr);
    opsdk_close(dev);
    return 1;
  }

  opsdk_cart_t cart;
  rc = require_cart(dev, &cart);
  if (rc != OPSDK_OK) {
    opsdk_close(dev);
    return 1;
  }
  if (cart.rom_size < OPSDK_ALIGN || cart.rom_size % OPSDK_ALIGN != 0) {
    fprintf(stderr, "Unsupported cartridge ROM size: %u B\n", cart.rom_size);
    opsdk_close(dev);
    return 1;
  }
  if (file_exists(out_path)) {
    fprintf(stderr, "%s: output file already exists, refusing to overwrite it\n", out_path);
    opsdk_close(dev);
    return 1;
  }

  uint8_t *rom = malloc(cart.rom_size);
  if (!rom) {
    fputs("Out of memory.\n", stderr);
    opsdk_close(dev);
    return 1;
  }
  progress_ctx_t progress = {.label = "Reading ROM", .last_pct = 0u};
  rc = opsdk_rom_read(dev, &cart, 0, cart.rom_size, rom, show_progress, &progress);
  fputc('\n', stderr);
  if (rc != OPSDK_OK && rc != OPSDK_ABORTED) goto fail;
  if (cancelled) {
    rc = OPSDK_ABORTED;
    goto fail;
  }

  uint32_t device_crc = 0;
  rc = opsdk_rom_crc32(dev, &cart, 0, cart.rom_size, &device_crc);
  if (rc != OPSDK_OK) goto fail;
  uint32_t local_crc = opsdk_crc32(0, rom, cart.rom_size);
  if (local_crc != device_crc) {
    fputs("The ROM changed or was corrupted during the read. Try again.\n", stderr);
    rc = OPSDK_E_PROTOCOL;
    goto done;
  }

  opsdk_cart_t after;
  rc = opsdk_cart_status(dev, &after);
  if (rc != OPSDK_OK) goto fail;
  if (!after.header_valid || !opsdk_same_cartridge(&cart, &after)) {
    fputs("The cartridge changed during the read. Reseat it and try again.\n", stderr);
    rc = OPSDK_E_PROTOCOL;
    goto done;
  }
  if (!write_new_file(out_path, rom, cart.rom_size)) {
    fprintf(stderr, "%s: cannot create output file (does it already exist?)\n", out_path);
    rc = OPSDK_E_IO;
    goto done;
  }
  printf("%s: %u B, CRC-32 %08X\n", out_path, cart.rom_size, device_crc);
  goto done;

fail:
  fprintf(stderr, "%s\n", rc == OPSDK_ABORTED ? "Cancelled." : opsdk_strerror(rc));
done:
  opsdk_close(dev);
  free(rom);
  return rc == OPSDK_OK ? 0 : 1;
}

static int cmd_save(const char *out_path, const char *port) {
  opsdk_t *dev = NULL;
  int rc = open_device(&dev, port);
  if (rc != OPSDK_OK) return 1;
  signal(SIGINT, on_sigint);

  opsdk_cart_t cart;
  rc = require_cart(dev, &cart);
  if (rc != OPSDK_OK) {
    opsdk_close(dev);
    return 1;
  }
  if (cart.save_size == 0) {
    fputs("This cartridge has no save to back up.\n", stderr);
    opsdk_close(dev);
    return 1;
  }
  if (file_exists(out_path)) {
    fprintf(stderr, "%s: output file already exists, refusing to overwrite it\n", out_path);
    opsdk_close(dev);
    return 1;
  }

  uint8_t *save = malloc(cart.save_size);
  if (!save) {
    fputs("Out of memory.\n", stderr);
    opsdk_close(dev);
    return 1;
  }
  rc = opsdk_save_read(dev, &cart, 0, cart.save_size, save);
  if (rc != OPSDK_OK) goto fail;
  if (cancelled) {
    rc = OPSDK_ABORTED;
    goto fail;
  }
  uint32_t device_crc = 0;
  rc = opsdk_save_crc32(dev, &cart, 0, cart.save_size, &device_crc);
  if (rc != OPSDK_OK) goto fail;
  if (opsdk_crc32(0, save, cart.save_size) != device_crc) {
    fputs("The save changed or was corrupted during the read. Try again.\n", stderr);
    rc = OPSDK_E_PROTOCOL;
    goto done;
  }

  opsdk_cart_t after;
  rc = opsdk_cart_status(dev, &after);
  if (rc != OPSDK_OK) goto fail;
  if (!after.header_valid || !opsdk_same_cartridge(&cart, &after)) {
    fputs("The cartridge changed during the read. Reseat it and try again.\n", stderr);
    rc = OPSDK_E_PROTOCOL;
    goto done;
  }
  if (!write_new_file(out_path, save, cart.save_size)) {
    fprintf(stderr, "%s: cannot create output file (does it already exist?)\n", out_path);
    rc = OPSDK_E_IO;
    goto done;
  }
  printf("%s: %u B, CRC-32 %08X\n", out_path, cart.save_size, device_crc);
  goto done;

fail:
  fprintf(stderr, "%s\n", rc == OPSDK_ABORTED ? "Cancelled." : opsdk_strerror(rc));
done:
  opsdk_close(dev);
  free(save);
  return rc == OPSDK_OK ? 0 : 1;
}

static uint8_t *read_whole_file(const char *path, long *size_out) {
  FILE *f = fopen(path, "rb");
  if (!f) return NULL;
  uint8_t *buf = NULL;
  if (fseek(f, 0, SEEK_END) == 0) {
    long size = ftell(f);
    if (size >= 0 && fseek(f, 0, SEEK_SET) == 0) {
      buf = malloc((size_t)(size ? size : 1));
      if (buf && size > 0 && fread(buf, 1, (size_t)size, f) != (size_t)size) {
        free(buf);
        buf = NULL;
      }
      if (buf) *size_out = size;
    }
  }
  fclose(f);
  return buf;
}

static int cmd_write_save(const char *in_path, const char *port) {
  long size = 0;
  uint8_t *data = read_whole_file(in_path, &size);
  if (!data) {
    fprintf(stderr, "%s: cannot read input file\n", in_path);
    return 1;
  }
  opsdk_t *dev = NULL;
  int rc = open_device(&dev, port);
  if (rc != OPSDK_OK) {
    free(data);
    return 1;
  }
  signal(SIGINT, on_sigint);

  uint8_t *check = NULL;
  bool session = false;
  opsdk_info_t info;
  if ((rc = opsdk_get_info(dev, &info)) != OPSDK_OK) {
    if (rc == OPSDK_UNKNOWN_COMMAND) fputs(no_sdk_message(), stderr);
    else fprintf(stderr, "Operator error: %s (%d)\n", opsdk_strerror(rc), rc);
    goto done;
  }
  if (!opsdk_has(&info, OPSDK_OP_SAVE_WRITE)) {
    fputs("This firmware cannot write saves.\n", stderr);
    rc = OPSDK_UNSUPPORTED;
    goto done;
  }

  opsdk_cart_t cart, held, now;
  rc = require_cart(dev, &cart);
  if (rc != OPSDK_OK) goto done;
  if (cart.flashcart || cart.counterfeit) {
    fputs("Writes are refused on this cartridge (flashcart or counterfeit).\n", stderr);
    rc = OPSDK_NOT_PERMITTED;
    goto done;
  }
  if (cart.save_size == 0) {
    fputs("This cartridge has no save chip.\n", stderr);
    rc = OPSDK_E_ARGUMENT;
    goto done;
  }
  if ((uint32_t)size != cart.save_size) {
    fprintf(stderr, "%s: file is %ld B but this cartridge's save is %u B\n", in_path, size,
            cart.save_size);
    rc = OPSDK_E_ARGUMENT;
    goto done;
  }

  rc = opsdk_session_begin(dev, &held);
  if (rc != OPSDK_OK) goto fail;
  session = true;
  if (!held.header_valid || !opsdk_same_cartridge(&cart, &held)) {
    fputs("The cartridge changed, nothing written.\n", stderr);
    rc = OPSDK_E_PROTOCOL;
    goto done;
  }

  progress_ctx_t progress = {.label = "Writing save", .last_pct = 0u};
  rc = opsdk_save_write(dev, &held, data, (uint32_t)size, show_progress, &progress);
  fputc('\n', stderr);
  if (rc == OPSDK_OK) {
    if (cancelled) {
      rc = OPSDK_ABORTED;
    } else {
      check = malloc(cart.save_size);
      if (!check) {
        rc = OPSDK_E_NO_MEMORY;
      } else {
        rc = opsdk_save_read(dev, &held, 0, held.save_size, check);
        if (rc == OPSDK_OK) rc = opsdk_cart_status(dev, &now);
        if (rc == OPSDK_OK) {
          if (now.header_valid && opsdk_same_cartridge(&cart, &now) &&
              memcmp(check, data, (size_t)size) == 0) {
            printf("Save written and verified (%u B).\n", (uint32_t)size);
          } else {
            fputs("Verification failed: the save read back does not match the input file.\n", stderr);
            rc = OPSDK_E_PROTOCOL;
          }
        }
      }
    }
  }
  if (rc != OPSDK_OK) {
    if (rc == OPSDK_ABORTED) {
      fputs("Cancelled. The save may be partly written.\n", stderr);
    } else {
      fprintf(stderr, "The write failed (%s). The save may be partly written.\n",
              opsdk_strerror(rc));
    }
  }
  goto done;

fail:
  fprintf(stderr, "Operator error: %s (%d)\n",
          rc == OPSDK_ABORTED ? "cancelled" : opsdk_strerror(rc), rc);
done:
  if (session) {
    int end_rc = opsdk_session_end(dev);
    if (rc == OPSDK_OK && end_rc != OPSDK_OK) {
      fprintf(stderr, "The session did not end cleanly: %s (%d)\n", opsdk_strerror(end_rc), end_rc);
      rc = end_rc;
    }
  }
  free(check);
  opsdk_close(dev);
  free(data);
  return rc == OPSDK_OK ? 0 : 1;
}

static void print_hex(const uint8_t *data, size_t size) {
  for (size_t i = 0; i < size; i++) {
    if (i % 16 == 0) fputs("    ", stdout);
    printf("%02X", data[i]);
    if (i % 16 == 15 || i + 1 == size) putchar('\n');
    else putchar(' ');
  }
}

static int cmd_rtc(const char *port) {
  opsdk_t *dev = NULL;
  int rc = open_device(&dev, port);
  if (rc != OPSDK_OK) return 1;

  opsdk_cart_t cart;
  rc = require_cart(dev, &cart);
  if (rc != OPSDK_OK) {
    opsdk_close(dev);
    return 1;
  }
  uint8_t raw[OPSDK_RTC_SIZE];
  rc = opsdk_rtc_read(dev, &cart, raw);
  if (rc == OPSDK_UNSUPPORTED) {
    fputs("This cartridge or firmware does not support RTC reads.\n", stderr);
  } else if (rc == OPSDK_OK) {
    opsdk_rtc4513_t clock;
    int drc = opsdk_rtc4513_decode(raw, &clock);
    if (drc == OPSDK_OK) {
      printf("RTC4513: 20%02u-%02u-%02u (weekday %u) %02u:%02u:%02u\n", clock.year, clock.month,
             clock.day, clock.weekday, clock.hour, clock.minute, clock.second);
      printf("  %s-hour, %s, %s, %s%s%s\n", clock.hour12 ? "12" : "24",
             clock.calendar ? "calendar mode" : "clock mode", clock.stopped ? "stopped" : "running",
             clock.lost_power ? "lost power, " : "", clock.valid ? "valid" : "invalid",
             clock.valid ? "" : " data");
    } else {
      printf("RTC data type 0x%02X is not RTC4513.\n", raw[0]);
    }
    puts("Raw RTC bytes:");
    print_hex(raw, sizeof(raw));
  } else {
    fprintf(stderr, "Operator error: %s (%d)\n", opsdk_strerror(rc), rc);
  }
  opsdk_close(dev);
  return rc == OPSDK_OK ? 0 : 1;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    usage(stderr);
    return 2;
  }
  const char *cmd = argv[1];
  if (strcmp(cmd, "-h") == 0 || strcmp(cmd, "--help") == 0) {
    usage(stdout);
    return 0;
  }
  if (strcmp(cmd, "--version") == 0 || strcmp(cmd, "version") == 0) {
    printf("cartool %s (opsdk %s)\n", CARTOOL_COMPAT_VERSION, opsdk_version());
    return 0;
  }
  if (strcmp(cmd, "info") == 0) {
    bool json = false;
    const char *port = NULL;
    for (int i = 2; i < argc; i++) {
      if (strcmp(argv[i], "--json") == 0) {
        json = true;
      } else if (port == NULL) {
        port = argv[i];
      } else {
        usage(stderr);
        return 2;
      }
    }
    return cmd_info(port, json);
  }
  if (strcmp(cmd, "rtc") == 0) {
    if (argc > 3) {
      usage(stderr);
      return 2;
    }
    return cmd_rtc(argc > 2 ? argv[2] : NULL);
  }
  if (strcmp(cmd, "rom") == 0 || strcmp(cmd, "save") == 0 || strcmp(cmd, "write-save") == 0) {
    if (argc < 3 || argc > 4) {
      usage(stderr);
      return 2;
    }
    const char *port = argc > 3 ? argv[3] : NULL;
    if (strcmp(cmd, "rom") == 0) return cmd_rom(argv[2], port);
    if (strcmp(cmd, "save") == 0) return cmd_save(argv[2], port);
    return cmd_write_save(argv[2], port);
  }
  usage(stderr);
  return 2;
}
