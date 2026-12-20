/**
 * Compile-time capacity limits and target layout configuration for d2qbe.
 * Keeps all compiler tables fixed-size so d2qbe stays within its self-hosted
 * `-betterC` subset without GC or dynamic arrays.
 */
module d2qbe.config;

enum MAX_PARAM_SIZE = 20;
enum MAX_MODULES = 100;
enum MAX_FUNCTIONS = 1000;
enum MAX_CONSTANTS = 500;
enum MAX_KNOWN_TYPES = 200;
enum MAX_ALIASES = 100;
enum MAX_STRUCT_MEMBERS = 32;
enum MAX_STRUCTS = 200;
enum MAX_TEMPLATES = 256;
enum MAX_TEMPLATE_PARAMS = 16;
enum MAX_FN_TYPES = 100;
enum MAX_CODE = 2000;

enum MAX_STRING_POOL = 1000;
enum MAX_GLOBALS = 200;
enum MAX_LOOP_STACK = 100;
enum MAX_LOCALS = 200;
enum MAX_REG_COUNT = 9999;
enum MAX_REG_TYPES = 10000;
enum MAX_ACTIVE_RAII = 500;

enum MAX_CTFE_DEPTH = 64;
enum MAX_CTFE_STEPS = 100000;
enum MAX_CTFE_LOCALS = 64;

enum TargetLayout {
  Native64,
  Wasm32,
}

TargetLayout target_layout = TargetLayout.Native64;
bool enable_unittest = false;
int unittest_count = 0;
