# Quarantine plan profile: what `quarantine_duplicates_V2.py plan` would move,
# in number of files and in storage space, and where it comes from.
#
# How to use: run section "0. Setup" once (it reads the plan - a few minutes
# for a large volume). After that, every other section runs on its own, in
# any order and as often as you like: each depends only on Setup, prints its
# tables and shows its plot. The last line of each section (ggsave/write_csv)
# exports it into output_folder - run it, or skip it. In RStudio, put the
# cursor in a section and press Ctrl+Alt+T (Run current section).
#
# Input: a move_plan_<timestamp>.csv written by `quarantine_duplicates_V2.py
# plan`, with its move_plan_<timestamp>_settings.json next to it (for the
# volume root). Section 1 also uses duplicates_check_V2.py's "<stem>_raw.csv"
# of the same scan, to put the plan in proportion to the whole volume.
# For a plan made with `--between FOLDER1 FOLDER2`, set between_folders to
# the same two folders: Setup then writes a raw listing of only those two
# folders (<raw stem>_between_raw.csv in output_folder) and section 1 puts the
# plan in proportion to them instead of the whole volume.
#
# Memory: a plan for a large volume is several GB (e.g. ~4 GB, ~6M rows), so it
# is never loaded whole - it's read in chunks and each chunk is reduced to a
# few small columns (paths are replaced by their top folder) before the next
# one is read. Peak ~1.3 GB for such a plan.
#
# Install once: install.packages(c("readr", "dplyr", "tidyr", "ggplot2", "scales", "forcats", "patchwork", "jsonlite"))

# ---- 0. Setup (run once) -----------------------------------------------------

library(readr)
library(dplyr)
library(tidyr)
library(ggplot2)
library(scales)
library(forcats)
library(patchwork)
library(jsonlite)

# Configuration.
# raw_path: duplicates_check_V2.py's raw listing of the same scan (section 1).
# NA = skip the whole-volume comparison.
# between_folders: the two folders of a `plan --between` run, written as in
# the raw listing, e.g. c(r"(T:\A)", r"(T:\B)"). NULL = use raw_path as it is.

plan_path       <- r"(C:\path\to\storage_analysis\Volume_A\quarantine_dry\move_plan_YYYYMMDD_HHMMSS.csv)"
raw_path        <- r"(C:\path\to\storage_analysis\Volume_A\duplicates_analysis\duplicates_volume_a_raw.csv)"
output_folder   <- r"(C:\path\to\storage_analysis\Volume_A\quarantine_dry)"
between_folders <- NULL

top_n         <- 15       # folders / groups shown in the "top" charts
chunk_rows     <- 500000    # rows read at a time (memory vs. speed)

# Plot style: validated default palette (light mode), categorical slots in
# fixed order, ink for all text, hairline grid.
surface <- "#fcfcfb"
ink     <- "#0b0b0b"
ink2    <- "#52514e"
muted   <- "#898781"
gridcol <- "#e1e0d9"
series  <- c("#2a78d6", "#eb6834", "#1baf7a", "#eda100")  # blue, orange, aqua, yellow

theme_plan <- theme_minimal(base_size = 11) +
  theme(
    plot.background    = element_rect(fill = surface, colour = NA),
    panel.background   = element_rect(fill = surface, colour = NA),
    panel.grid.minor   = element_blank(),
    panel.grid.major.y = element_blank(),
    panel.grid.major.x = element_line(colour = gridcol, linewidth = 0.3),
    axis.text          = element_text(colour = muted),
    axis.title         = element_text(colour = ink2),
    plot.title         = element_text(colour = ink, face = "bold"),
    plot.subtitle      = element_text(colour = ink2),
    plot.caption       = element_text(colour = muted, hjust = 0),
    legend.text        = element_text(colour = ink2),
    legend.title       = element_blank(),
    legend.position    = "top",
    legend.justification = "left"
  )

fmt_files <- label_comma()
fmt_size  <- function(gb) ifelse(gb == 0, "0", ifelse(gb >= 1024, sprintf("%.2f TB", gb / 1024),
                          ifelse(gb >= 1, sprintf("%.0f GB", gb), sprintf("%.1f MB", gb * 1024))))
fmt_pct   <- function(x) ifelse(x < 0.001 & x > 0, "<0.1%", percent(x, accuracy = 0.1))

# Export a plot as <output_folder>/<name>.png (the last line of each section).
export_plot <- function(plot, name, width = 10, height = 6) {
  path <- file.path(output_folder, paste0(name, ".png"))
  ggsave(path, plot, width = width, height = height, dpi = 150, bg = surface)
  cat(sprintf("Saved: %s\n", path))
}

# Two bars (Files, Space), each split 100% by `fill_column`. With `by` (a
# column such as the --between folder), two bars per value of it:
# "Files: A", "Files: B", "Space: A", "Space: B", each 100% of its own folder.
share_bars <- function(data, fill_column, title, subtitle, caption, by = NULL) {
  long <- data %>%
    pivot_longer(c(files, gb), names_to = "metric", values_to = "value") %>%
    mutate(metric = recode(metric, files = "Files", gb = "Space"))
  if (is.null(by)) {
    long <- long %>% mutate(bar = factor(metric, levels = c("Space", "Files")))
  } else {
    values <- unique(data[[by]])
    bars   <- as.vector(t(outer(c("Files", "Space"), values, paste, sep = ": ")))
    long   <- long %>% mutate(bar = factor(paste(metric, .data[[by]], sep = ": "), levels = rev(bars)))
  }
  long <- long %>% group_by(bar) %>% mutate(share = value / sum(value)) %>% ungroup()
  ggplot(long, aes(x = share, y = bar, fill = .data[[fill_column]])) +
    geom_col(width = 0.55, colour = surface, linewidth = 0.6, position = position_stack(reverse = TRUE)) +
    geom_text(aes(label = ifelse(share >= 0.04, fmt_pct(share), "")), colour = ink, size = 3.6,
              position = position_stack(vjust = 0.5, reverse = TRUE)) +
    scale_fill_manual(values = series, drop = FALSE) +
    scale_x_continuous(labels = percent, expand = expansion(mult = c(0, 0.01))) +
    labs(title = title, subtitle = subtitle, x = NULL, y = NULL, caption = caption) +
    theme_plan + guides(fill = guide_legend(nrow = 2))
}

# One horizontal bar per category, value labels at the bar ends.
hbar <- function(data, x, y, labels, title, axis_labels = label_comma(), y_title = NULL) {
  ggplot(data, aes(x = .data[[x]], y = .data[[y]])) +
    geom_col(width = 0.6, fill = series[1]) +
    geom_text(aes(label = labels), hjust = -0.1, colour = ink, size = 3.3) +
    scale_x_continuous(labels = axis_labels, expand = expansion(mult = c(0, 0.6))) +
    coord_cartesian(clip = "off") +
    labs(title = title, x = NULL, y = y_title) + theme_plan
}

dir.create(output_folder, showWarnings = FALSE, recursive = TRUE)
settings   <- fromJSON(sub("\\.csv$", "_settings.json", plan_path))
root       <- settings$root
prefix_len <- nchar(root) + 2  # root + "\"

# Folder as a lower-case prefix ending in "\" (so T:\A doesn't match T:\AB).
folder_prefix <- function(folders) {
  tolower(paste0(sub("[\\\\/]+$", "", gsub("/", "\\", folders, fixed = TRUE)), "\\"))
}

# Write the rows of `raw_path` under either folder to `out_path`. Everything is
# read and written as text, so mtime, sizes and md5 stay exactly as
# duplicates_check_V2.py wrote them and the file is still a valid raw listing.
# Returns the files and GB per folder (side = its label).
write_between_raw <- function(raw_path, folders, labels, out_path) {
  header <- names(read_csv(raw_path, n_max = 0, col_types = cols(.default = col_character())))
  if (!"path" %in% header) stop(sprintf("'%s' has no 'path' column; it must be a raw listing.", raw_path))
  prefixes <- folder_prefix(folders)
  counts   <- numeric(length(prefixes))
  gbs      <- numeric(length(prefixes))
  read_csv_chunked(
    raw_path,
    SideEffectChunkCallback$new(function(x, pos) {
      paths <- tolower(x$path)
      hits  <- sapply(prefixes, function(p) startsWith(paths, p))
      hits  <- matrix(hits, nrow = nrow(x))
      size  <- suppressWarnings(as.numeric(x$size_gb))
      size[is.na(size)] <- 0
      counts <<- counts + colSums(hits)
      gbs    <<- gbs + colSums(hits * size)
      keep  <- rowSums(hits) > 0
      if (pos == 1 || any(keep)) write_csv(x[keep, ], out_path, append = pos > 1, na = "")
    }),
    chunk_size = chunk_rows, col_types = cols(.default = col_character()), na = character()
  )
  for (i in seq_along(folders)) cat(sprintf("  %s: %s files\n", folders[i], fmt_files(counts[i])))
  if (any(counts == 0)) {
    warning("A between folder matched no file in the raw listing: check its spelling ",
            "(same drive letter or \\\\server\\share as in the listing).")
  }
  tibble(side = labels, files = counts, gb = gbs)
}

# A between folder as shown in the plots: relative to the root when under it.
side_label <- function(folders) {
  f <- sub("[\\\\/]+$", "", gsub("/", "\\", folders, fixed = TRUE))
  r <- folder_prefix(root)
  ifelse(startsWith(tolower(f), r), substring(f, nchar(r) + 1), f)
}

# Which between folder each path is in (NA: neither).
plan_side <- function(paths) {
  p   <- tolower(paths)
  out <- rep(NA_character_, length(p))
  for (i in seq_along(between_prefixes)) out[startsWith(p, between_prefixes[i])] <- between_labels[i]
  out
}

# How the plan chose its keepers, from the settings (for captions).
keeper_rule <- function() {
  rule <- sprintf("--keeper %s", settings$keeper)
  pr   <- unlist(settings$prefer_remove)
  if (length(pr) == 0) return(sprintf("Keeper chosen by %s.", rule))
  n <- settings$keeper_stats$groups_prefer_remove
  sprintf("Keeper chosen outside --prefer-remove %s in %s group(s); otherwise by %s.",
          paste(sprintf("'%s'", pr), collapse = ", "), if (is.null(n)) "?" else fmt_files(n), rule)
}

between_mode <- !is.null(between_folders)
if (between_mode) {
  if (length(between_folders) != 2 || anyNA(between_folders)) stop("between_folders must be two folders, or NULL.")
  if (is.na(raw_path) || !file.exists(raw_path)) stop(sprintf("between_folders needs the raw listing, not found: %s", raw_path))
  if (!is.null(settings$between) &&
      !setequal(folder_prefix(settings$between), folder_prefix(between_folders))) {
    warning(sprintf("The plan was made with --between '%s' '%s', not with between_folders.",
                    settings$between[1], settings$between[2]))
  }
  between_raw_path <- file.path(output_folder, sub("(_raw)?\\.csv$", "_between_raw.csv", basename(raw_path)))
  cat(sprintf("Writing the raw listing of the two between folders to: %s\n", between_raw_path))
  between_prefixes <- folder_prefix(between_folders)
  between_labels   <- side_label(between_folders)
  between_totals   <- write_between_raw(raw_path, between_folders, between_labels, between_raw_path)
  raw_path <- between_raw_path
} else if (!is.null(settings$between)) {
  cat(sprintf(paste0("Note: the plan was made with --between '%s' '%s'. Set between_folders to them to ",
                     "compare the plan with those two folders instead of the whole volume.\n"),
              settings$between[1], settings$between[2]))
}

# Folder of a path, relative to the root (file name dropped).
rel_dir <- function(paths) {
  rel <- substring(paths, prefix_len)
  ifelse(grepl("\\", rel, fixed = TRUE), sub("\\\\[^\\\\]*$", "", rel), "(root)")
}
# First two folder levels, e.g. "attune\db-backup".
top_folder <- function(dirs) sub("^([^\\\\]*(\\\\[^\\\\]*)?).*$", "\\1", dirs)

reduce_chunk <- function(x, pos) {
  tibble(
    action     = x$action,
    reason     = x$reason,
    md5        = x$md5,
    size_bytes = x$size_bytes,
    folder     = top_folder(rel_dir(x$original_path)),
    side       = if (between_mode) plan_side(x$original_path) else NA_character_,
    keeper_path = ifelse(x$action == "KEEP", x$original_path, NA_character_)  # one per group
  )
}

cat(sprintf("Reading plan in chunks of %s rows: %s\n", fmt_files(chunk_rows), plan_path))
plan <- read_csv_chunked(
  plan_path, DataFrameCallback$new(reduce_chunk), chunk_size = chunk_rows,
  col_types = cols_only(
    action = col_character(), reason = col_character(), md5 = col_character(),
    size_bytes = col_double(), original_path = col_character()
  ),
  na = character()  # keep "" as "" (an empty reason/keeper is not missing data)
)
moves       <- plan %>% filter(action == "MOVE")
moved_files <- nrow(moves)
moved_gb    <- sum(moves$size_bytes) / 2^30
invisible(gc())
cat(sprintf("Plan loaded: %s rows, %s to move (%s).\n", fmt_files(nrow(plan)), fmt_files(moved_files), fmt_size(moved_gb)))

# ---- 1. What the plan does, in files and in space ------------------------------
# Needs the raw listing (raw_path) for the whole-volume view; read here only.

by_action <- plan %>%
  group_by(action) %>%
  summarise(files = n(), gb = sum(size_bytes) / 2^30, .groups = "drop")
print(by_action)
print(plan %>% filter(action == "SKIP") %>% count(reason, sort = TRUE, name = "files"))

share_levels <- c("Moved to duplicates", "Stays: keeper (one per group)", "Stays: skipped duplicate",
                  if (between_mode) "Stays: no copy in the other folder" else "Stays: unique file (no duplicate)")
share <- by_action %>%
  mutate(category = recode(action, MOVE = share_levels[1], KEEP = share_levels[2], SKIP = share_levels[3])) %>%
  select(category, files, gb)

base_label <- "of the files in duplicate groups"
if (!is.na(raw_path) && file.exists(raw_path)) {
  cat(sprintf("Reading volume totals from: %s\n", raw_path))
  volume <- read_csv_chunked(
    raw_path,
    DataFrameCallback$new(function(x, pos) tibble(files = nrow(x), gb = sum(x$size_gb, na.rm = TRUE))),
    chunk_size = chunk_rows, col_types = cols_only(size_gb = col_double())
  ) %>% summarise(files = sum(files), gb = sum(gb))
  share <- bind_rows(share, tibble(
    category = share_levels[4], files = volume$files - nrow(plan), gb = volume$gb - sum(by_action$gb)
  ))
  base_label <- if (between_mode) "of the two between folders" else "of the volume"
} else {
  cat(sprintf("Raw listing not found (%s) - showing the plan's files only.\n", raw_path))
}
share <- share %>% mutate(category = factor(category, levels = share_levels[share_levels %in% category]))
print(share)

share_subtitle <- sprintf("Moved: %s files (%s %s) = %s (%s %s)",
                          fmt_files(moved_files), fmt_pct(moved_files / sum(share$files)), base_label,
                          fmt_size(moved_gb), fmt_pct(moved_gb / sum(share$gb)), base_label)
share_caption <- paste(c(strwrap(keeper_rule(), 140), basename(plan_path)), collapse = "\n")

if (between_mode) {
  # Per --between folder: where the moves come from and where the keepers stay,
  # each bar 100% of that folder's files (from the two-folder raw listing).
  plan_by_side <- plan %>%
    group_by(side, action) %>%
    summarise(files = n(), gb = sum(size_bytes) / 2^30, .groups = "drop")
  share_side <- plan_by_side %>%
    mutate(category = recode(action, MOVE = share_levels[1], KEEP = share_levels[2], SKIP = share_levels[3])) %>%
    select(side, category, files, gb) %>%
    bind_rows(
      between_totals %>%
        left_join(plan_by_side %>% group_by(side) %>% summarise(pf = sum(files), pg = sum(gb)), by = "side") %>%
        transmute(side, category = share_levels[4], files = files - coalesce(pf, 0), gb = gb - coalesce(pg, 0))
    ) %>%
    complete(side = between_labels, category = share_levels, fill = list(files = 0, gb = 0)) %>%
    group_by(category) %>% filter(category %in% share_levels[1:2] | sum(files) > 0) %>% ungroup() %>%
    mutate(side = factor(side, levels = between_labels),
           category = factor(category, levels = share_levels[share_levels %in% category])) %>%
    arrange(side, category)
  print(share_side, n = Inf)
  moved_by_side <- share_side %>% filter(category == share_levels[1])
  share_subtitle <- paste0(share_subtitle, "\n", paste(
    sprintf("%s: %s moved (%s), %s keepers", moved_by_side$side, fmt_files(moved_by_side$files),
            fmt_size(moved_by_side$gb), fmt_files(share_side$files[share_side$category == share_levels[2]])),
    collapse = "  |  "))
  p_share <- share_bars(share_side, "category", by = "side",
                        title = "What the plan moves, per --between folder: share of files vs share of space",
                        subtitle = share_subtitle, caption = share_caption)
  share_height <- 5.5
} else {
  p_share <- share_bars(share, "category",
                        title = "What the plan moves: share of files vs share of space",
                        subtitle = share_subtitle, caption = share_caption)
  share_height <- 4
}
print(p_share)
export_plot(p_share, "quarantine_volume_share", height = share_height)

# ---- 2. Size of the files to move -----------------------------------------------

size_breaks <- c(0, 10 * 2^10, 2^20, 100 * 2^20, 2^30, Inf)
size_labels <- c("< 10 KB", "10 KB - 1 MB", "1 - 100 MB", "100 MB - 1 GB", "> 1 GB")
sizes <- moves %>%
  mutate(size_class = cut(size_bytes, size_breaks, size_labels, right = FALSE)) %>%
  group_by(size_class) %>%
  summarise(files = n(), gb = sum(size_bytes) / 2^30, .groups = "drop") %>%
  complete(size_class, fill = list(files = 0, gb = 0)) %>%
  mutate(files_share = files / sum(files), gb_share = gb / sum(gb), size_class = fct_rev(size_class))
print(sizes)

p_sizes <- hbar(sizes, "files_share", "size_class",
                sprintf("%s (%s)", fmt_pct(sizes$files_share), fmt_files(sizes$files)),
                "Share of files to move", axis_labels = percent) +
  hbar(sizes, "gb_share", "size_class",
       sprintf("%s (%s)", fmt_pct(sizes$gb_share), fmt_size(sizes$gb)),
       "Share of space to free", axis_labels = percent) +
  plot_annotation(
    title = "Files to move by size: share of files vs share of space",
    subtitle = sprintf("%s files, %s in total", fmt_files(moved_files), fmt_size(moved_gb)),
    caption = basename(plan_path), theme = theme_plan
  )
print(p_sizes)
export_plot(p_sizes, "quarantine_move_size_classes", height = 4.5)

# ---- 3. Copies per group (+ top groups CSV) --------------------------------------

groups <- plan %>%
  group_by(md5) %>%
  summarise(
    copies   = n(),
    moves    = sum(action == "MOVE"),
    gb_moved = sum(size_bytes[action == "MOVE"]) / 2^30,
    size_one = first(size_bytes),
    keeper   = first(keeper_path[action == "KEEP"]),
    .groups  = "drop"
  )
copy_breaks <- c(2, 3, 6, 11, 51, 201, 1001, Inf)
copy_labels <- c("2", "3-5", "6-10", "11-50", "51-200", "201-1,000", "> 1,000")
copies <- groups %>%
  mutate(bin = cut(copies, copy_breaks, copy_labels, right = FALSE)) %>%
  group_by(bin) %>%
  summarise(groups = n(), files = sum(copies), .groups = "drop") %>%
  complete(bin, fill = list(groups = 0, files = 0)) %>%
  mutate(bin = fct_rev(bin))
print(copies)

largest <- groups %>% slice_max(copies, n = 1, with_ties = FALSE)
p_copies <- hbar(copies, "groups", "bin", fmt_files(copies$groups), "Number of groups",
                 y_title = "Identical copies per group") +
  hbar(copies, "files", "bin", fmt_files(copies$files), "Number of files in those groups") +
  plot_annotation(
    title = "How many identical copies each file has",
    subtitle = sprintf("%s groups | median %s copies, mean %.1f | largest group: %s copies of %s",
                       fmt_files(nrow(groups)), median(groups$copies), mean(groups$copies),
                       fmt_files(largest$copies),
                       ifelse(largest$size_one == 0, "an empty file (all skipped)",
                              paste("a", fmt_size(largest$size_one / 2^30), "file"))),
    caption = basename(plan_path), theme = theme_plan
  )
print(p_copies)
export_plot(p_copies, "quarantine_copies_per_group", height = 4.5)

top_groups <- bind_rows(
  `most copies` = groups %>% slice_max(copies, n = top_n, with_ties = FALSE),
  `most space`  = groups %>% slice_max(gb_moved, n = top_n, with_ties = FALSE),
  .id = "ranking"
) %>% mutate(gb_moved = round(gb_moved, 3))
print(top_groups %>% select(ranking, copies, gb_moved, keeper), n = 2 * top_n)
write_csv(top_groups, file.path(output_folder, "quarantine_top_groups.csv"))

# ---- 4. Where the files to move are (top folders) --------------------------------

folders <- moves %>%
  group_by(folder) %>%
  summarise(files = n(), gb = sum(size_bytes) / 2^30, .groups = "drop")
print(folders %>% arrange(desc(files)), n = top_n)

top_files <- folders %>% slice_max(files, n = top_n, with_ties = FALSE) %>% mutate(folder = fct_reorder(folder, files))
top_space <- folders %>% slice_max(gb, n = top_n, with_ties = FALSE) %>% mutate(folder = fct_reorder(folder, gb))
p_folders <- hbar(top_files, "files", "folder", fmt_files(top_files$files), sprintf("Top %d by files to move", top_n)) +
  hbar(top_space, "gb", "folder", fmt_size(top_space$gb), sprintf("Top %d by space to free", top_n), axis_labels = fmt_size) +
  plot_annotation(
    title = "Where the files to move are (first two folder levels under the root)",
    subtitle = sprintf("Root: %s", root),
    caption = basename(plan_path), theme = theme_plan
  )
print(p_folders)
export_plot(p_folders, "quarantine_top_folders", width = 13, height = 6)
