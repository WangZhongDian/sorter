//! File sorter library.
//!
//! The public surface is intentionally small:
//! - `Config` loads/saves the sorter configuration as JSON.
//! - `sortOnce` performs one scan of the work directory.
//! - `watch` polls (default) or watches with system events and sorts new files.
//! - `PresetStore` manages named configurations under the user config dir.

const std = @import("std");

pub const config = @import("config.zig");
pub const preset = @import("preset.zig");
pub const sorter = @import("sorter.zig");

pub const Config = config.Config;
pub const Rule = Config.Rule;
pub const RuleSpec = Config.RuleSpec;

pub const PresetStore = preset.Store;
pub const defaultPresetDir = preset.defaultDir;
pub const validatePresetName = preset.validateName;

pub const Match = sorter.Match;
pub const SortStats = sorter.Stats;
pub const SortOptions = sorter.Options;
pub const SortEvent = sorter.Event;
pub const SortObserver = sorter.Observer;
pub const WatchOptions = sorter.WatchOptions;
pub const WatchStats = sorter.WatchStats;
pub const WatchMode = sorter.WatchMode;
pub const WatchHooks = sorter.WatchHooks;
pub const WatchStatus = sorter.WatchStatus;
pub const ScanReason = sorter.ScanReason;
pub const ScanResult = sorter.ScanResult;
pub const matchFileName = sorter.matchFileName;
pub const ensureDirectories = sorter.ensureDirectories;
pub const sortOnce = sorter.sortOnce;
pub const watch = sorter.watch;
pub const default_interval = sorter.default_interval;
pub const default_fallback_interval = sorter.default_fallback_interval;
pub const default_event_debounce = sorter.default_event_debounce;
pub const default_event_max_debounce = sorter.default_event_max_debounce;

test {
    _ = @import("config.zig");
    _ = @import("preset.zig");
    _ = @import("sorter.zig");
    _ = @import("event.zig");
    _ = std;
}
