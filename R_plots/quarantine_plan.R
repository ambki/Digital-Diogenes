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
# Section 5 (file types) reads that same listing once more, for the files that
# aren't in the plan. Section 6 is an interactive table of the files themselves
# (in the Viewer, and saved as a web page to open in the browser).
#
# Memory: a plan for a large volume is several GB (e.g. ~4 GB, ~6M rows), so it
# is never loaded whole - it's read in chunks and each chunk is reduced to a
# few small columns (paths are replaced by their top folder) before the next
# one is read. Peak ~1.3 GB for such a plan. Section 6 re-reads the plan and
# the listing, keeping full rows for at most table_cap files per group.
#
# Install once: install.packages(c("readr", "dplyr", "tidyr", "ggplot2", "scales", "forcats", "patchwork", "jsonlite", "reactable", "htmlwidgets"))

# ---- 0. Setup (run once) -----------------------------------------------------

library(readr)
library(dplyr)
library(tidyr)
library(ggplot2)
library(scales)
library(forcats)
library(patchwork)
library(jsonlite)
library(reactable)
library(htmlwidgets)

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
table_cap     <- 500      # files per group in the interactive table (the largest)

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

# Interactive table, one group per value of `group` (click a group to open it):
# sort by any column, filter each column, or search them all. `group` holds
# the group's title. Shown in the Viewer; export_table() saves it as a web page.
files_table <- function(rows, title, subtitle, group_name = "Group") {
  mono <- list(fontFamily = "Consolas, monospace", fontSize = "12px")
  known <- list(
    group         = colDef(name = group_name, minWidth = 420,
                           grouped = JS("function(cell) { return cell.value }")),  # the title has the totals
    file          = colDef(name = "File", minWidth = 220),
    folder        = colDef(name = "Folder (under the root)", minWidth = 280, style = mono),
    size_mb       = colDef(name = "Size (MB)", minWidth = 90, format = colFormat(digits = 1, separators = TRUE)),
    modified      = colDef(name = "Modified", minWidth = 150),
    reason        = colDef(name = "Reason", minWidth = 150),
    detail        = colDef(name = "Detail", minWidth = 280),
    keeper_path   = colDef(name = "Kept copy (for a moved file)", minWidth = 450, style = mono),
    md5           = colDef(name = "md5", minWidth = 150, style = mono),
    original_path = colDef(name = "Path", minWidth = 450, style = mono)
  )
  widget <- reactable(
    rows, groupBy = "group", columns = known[intersect(names(known), names(rows))],
    filterable = TRUE, searchable = TRUE, resizable = TRUE, striped = TRUE, compact = TRUE, wrap = FALSE,
    defaultPageSize = 25, showPageSizeOptions = TRUE, pageSizeOptions = c(25, 100, 500),
    theme = reactableTheme(color = ink, backgroundColor = surface, borderColor = gridcol,
                           stripedColor = "#f3f2ee", highlightColor = "#ebeae4",
                           headerStyle = list(color = ink2), style = list(fontFamily = "Segoe UI, sans-serif"))
  )
  prependContent(widget,
    htmltools::tags$h3(title, style = sprintf("color:%s;font-family:Segoe UI,sans-serif;margin:8px 0 2px", ink)),
    htmltools::tags$p(subtitle, style = sprintf("color:%s;font-family:Segoe UI,sans-serif;margin:0 0 10px;white-space:pre-line", ink2)))
}

# Save an interactive table as <output_folder>/<name>.html. A single file
# needs pandoc (RStudio comes with it); without it, the page's scripts go in
# a <name>_files folder next to it - keep the two together.
export_table <- function(widget, name) {
  path <- file.path(output_folder, paste0(name, ".html"))
  single <- tryCatch({
    saveWidget(widget, path, selfcontained = TRUE, title = name, background = surface)
    TRUE
  }, error = function(e) FALSE)
  if (!single) saveWidget(widget, path, selfcontained = FALSE, title = name, background = surface)
  cat(sprintf("Saved: %s%s\n", path, if (single) "" else sprintf(" (+ folder %s_files: pandoc not found)", name)))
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

# The outcomes every section uses (plots, table, isolate), in this order.
share_levels <- c("Moved to duplicates", "Stays: keeper (one per group)", "Stays: skipped duplicate",
                  if (between_mode) "Stays: no copy in the other folder" else "Stays: unique file (no duplicate)")
outcome_of <- function(action) recode(action, MOVE = share_levels[1], KEEP = share_levels[2], SKIP = share_levels[3])

# Folder of a path, relative to the root (file name dropped).
rel_dir <- function(paths) {
  rel <- substring(paths, prefix_len)
  ifelse(grepl("\\", rel, fixed = TRUE), sub("\\\\[^\\\\]*$", "", rel), "(root)")
}
# First two folder levels, e.g. "attune\db-backup".
top_folder <- function(dirs) sub("^([^\\\\]*(\\\\[^\\\\]*)?).*$", "\\1", dirs)

# File type of a path (section 5): its lower-case extension (".fcs"), or
# "(no extension)"; the pipeline's own notes and tape index count as
# "pipeline note" rather than as .txt/.csv data.
pipeline_names <- c("archived_files_location.txt", "original_file_location.txt", "_archived_to_tape.csv")
file_type <- function(paths) {
  name <- tolower(sub("^.*[\\\\/]", "", paths))
  ext  <- tools::file_ext(name)
  ifelse(name %in% pipeline_names, "pipeline note", ifelse(ext == "", "(no extension)", paste0(".", ext)))
}

reduce_chunk <- function(x, pos) {
  tibble(
    action     = x$action,
    reason     = x$reason,
    md5        = x$md5,
    size_bytes = x$size_bytes,
    folder     = top_folder(rel_dir(x$original_path)),
    side       = if (between_mode) plan_side(x$original_path) else NA_character_,
    type       = file_type(x$original_path),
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
raw_types   <- NULL  # file types of the raw listing, read by section 5 the first time it runs
invisible(gc())
cat(sprintf("Plan loaded: %s rows, %s to move (%s).\n", fmt_files(nrow(plan)), fmt_files(moved_files), fmt_size(moved_gb)))

# ---- 1. What the plan does, in files and in space ------------------------------
# Needs the raw listing (raw_path) for the whole-volume view; read here only.

by_action <- plan %>%
  group_by(action) %>%
  summarise(files = n(), gb = sum(size_bytes) / 2^30, .groups = "drop")
print(by_action)
print(plan %>% filter(action == "SKIP") %>% count(reason, sort = TRUE, name = "files"))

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

# ---- 5. File types: what moves and what stays ------------------------------------
# One row of panels per outcome (and, with between_folders, per folder): the
# file types it is made of, as a share of its files (left) and of its space
# (right). The files outside the plan (unique / no copy in the other folder)
# come from the raw listing, read here the first time (chunked; only the counts
# per type are kept). Every file type is shown.

if (is.null(raw_types) && !is.na(raw_path) && file.exists(raw_path)) {
  cat(sprintf("Reading file types from: %s\n", raw_path))
  raw_types <- read_csv_chunked(
    raw_path,
    DataFrameCallback$new(function(x, pos) {
      tibble(side = if (between_mode) plan_side(x$path) else NA_character_,
             type = file_type(x$path), gb = coalesce(x$size_gb, 0)) %>%
        group_by(side, type) %>% summarise(files = n(), gb = sum(gb), .groups = "drop")
    }),
    chunk_size = chunk_rows, col_types = cols_only(path = col_character(), size_gb = col_double())
  ) %>%
    group_by(side, type) %>% summarise(files = sum(files), gb = sum(gb), .groups = "drop")
}

plan_types <- plan %>%
  group_by(side, action, type) %>%
  summarise(files = n(), gb = sum(size_bytes) / 2^30, .groups = "drop") %>%
  mutate(outcome = recode(action, MOVE = share_levels[1], KEEP = share_levels[2], SKIP = share_levels[3])) %>%
  select(side, outcome, type, files, gb)
types <- plan_types
if (!is.null(raw_types)) {
  in_plan <- plan_types %>% group_by(side, type) %>% summarise(pf = sum(files), pg = sum(gb), .groups = "drop")
  types <- bind_rows(types, raw_types %>%
    left_join(in_plan, by = c("side", "type")) %>%
    transmute(side, outcome = share_levels[4], type,
              files = files - coalesce(pf, 0), gb = pmax(gb - coalesce(pg, 0), 0)) %>%
    filter(files > 0))
} else {
  cat("No raw listing - showing the plan's files only.\n")
}

# One row per folder + outcome, in a fixed order (folder, then outcome), each
# titled with its folder and outcome; inside each, the most files on top.
types <- types %>%
  mutate(outcome = factor(outcome, levels = share_levels)) %>%
  arrange(side, outcome) %>%
  mutate(panel = if (between_mode) paste0(side, "  \u00b7  ", outcome) else as.character(outcome),
         panel = factor(panel, levels = unique(panel))) %>%
  group_by(panel) %>%
  mutate(files_share = files / sum(files), gb_share = if (sum(gb) > 0) gb / sum(gb) else 0) %>%
  ungroup()
print(types %>% arrange(panel, desc(files)) %>% select(any_of(if (between_mode) "side"), outcome, type, files, gb, files_share, gb_share),
      n = Inf)

# Each folder keeps its own bar colour (the folder name is in every row title).
side_fill <- if (between_mode) setNames(series[seq_along(between_labels)], between_labels) else NULL
type_bars <- function(d, value, label, title, subtitle, fill) {
  ggplot(d, aes(x = .data[[value]], y = type)) +
    geom_col(width = 0.6, fill = fill) +
    geom_text(aes(label = .data[[label]]), hjust = -0.1, colour = ink, size = 3) +
    scale_x_continuous(labels = percent, limits = c(0, 1), expand = expansion(mult = c(0, 0.45))) +
    coord_cartesian(clip = "off") +
    labs(title = title, subtitle = subtitle, x = NULL, y = NULL) +
    theme_plan +
    theme(plot.title.position = "plot", plot.title = element_text(colour = ink, face = "bold", size = 11),
          plot.subtitle = element_text(colour = muted, size = 9))
}
type_rows <- lapply(split(types, types$panel, drop = TRUE), function(d) {
  d <- d %>% mutate(type = factor(type, levels = type[order(files, gb)]),
                    files_label = sprintf("%s (%s)", fmt_pct(files_share), fmt_files(files)),
                    gb_label    = sprintf("%s (%s)", fmt_pct(gb_share), fmt_size(gb)))
  fill <- if (between_mode) side_fill[[as.character(d$side[1])]] else series[1]
  list(type_bars(d, "files_share", "files_label", as.character(d$panel[1]), "Share of its files", fill),
       type_bars(d, "gb_share", "gb_label", NULL, "Share of its space", fill))
})
n_types <- sapply(split(types, types$panel, drop = TRUE), nrow)
p_types <- wrap_plots(unlist(type_rows, recursive = FALSE), ncol = 2, byrow = TRUE, heights = n_types + 1.5) +
  plot_annotation(
    title = "File types: what moves and what stays",
    subtitle = sprintf("One row per %soutcome: which file types its files and its space are made of",
                       if (between_mode) "folder and " else ""),
    caption = paste0("pipeline note = ", paste(pipeline_names, collapse = ", "), ". ", basename(plan_path)),
    theme = theme_plan
  )
print(p_types)
export_plot(p_types, "quarantine_file_types", width = 13,
            height = min(49, 1.2 + 0.22 * sum(n_types) + 0.75 * length(n_types)))
write_csv(types %>% select(any_of(if (between_mode) "side"), outcome, type, files, gb, files_share, gb_share),
          file.path(output_folder, "quarantine_file_types.csv"))

# ---- 6. The files themselves, per outcome and file type (interactive table) ------
# One group per (folder +) outcome + file type, as in section 5: click it to see
# its files, sort and filter any column, or search them all. A moved file shows
# the copy that is kept. Re-reads the plan and the raw listing, keeping the
# table_cap largest files per group; each group's title counts all of them.
# Files outside the plan are those of the listing whose md5 isn't in the plan
# (a plan holds every copy of the groups it covers).

group_cols <- c("side", "outcome", "type")
keep_largest <- function(x) {
  x %>% group_by(across(all_of(group_cols))) %>% slice_max(size_bytes, n = table_cap, with_ties = FALSE) %>% ungroup()
}

cat(sprintf("Reading %s (up to %s files per group) ...\n", basename(plan_path), fmt_files(table_cap)))
table_rows <- read_csv_chunked(
  plan_path,
  DataFrameCallback$new(function(x, pos) {
    x %>% transmute(side = if (between_mode) plan_side(original_path) else NA_character_,
                    outcome = outcome_of(action), type = file_type(original_path),
                    size_bytes = coalesce(size_bytes, 0), modified, md5, reason, detail,
                    keeper_path = ifelse(action == "MOVE", keeper_path, ""), original_path) %>%
      keep_largest()
  }),
  chunk_size = chunk_rows, na = character(),
  col_types = cols_only(action = col_character(), reason = col_character(), detail = col_character(),
                        md5 = col_character(), size_bytes = col_double(), modified = col_character(),
                        original_path = col_character(), keeper_path = col_character())
) %>% keep_largest()
table_totals <- plan %>%
  group_by(side, outcome = outcome_of(action), type) %>%
  summarise(n = n(), gb = sum(size_bytes) / 2^30, .groups = "drop")

if (!is.na(raw_path) && file.exists(raw_path)) {
  cat(sprintf("Reading %s for the files outside the plan ...\n", basename(raw_path)))
  plan_md5  <- unique(plan$md5[plan$md5 != ""])
  raw_parts <- list()
  raw_rows  <- read_csv_chunked(
    raw_path,
    DataFrameCallback$new(function(x, pos) {
      rows <- x %>%
        filter(md5 == "" | !md5 %in% plan_md5) %>%
        transmute(side = if (between_mode) plan_side(path) else NA_character_,
                  outcome = share_levels[4], type = file_type(path),
                  size_bytes = coalesce(suppressWarnings(as.numeric(size_gb)), 0) * 2^30,
                  modified = mtime, md5, reason = "", detail = "", keeper_path = "", original_path = path)
      raw_parts[[length(raw_parts) + 1]] <<- rows %>%
        group_by(across(all_of(group_cols))) %>% summarise(n = n(), gb = sum(size_bytes) / 2^30, .groups = "drop")
      keep_largest(rows)
    }),
    chunk_size = chunk_rows, na = character(),
    col_types = cols_only(path = col_character(), mtime = col_character(), md5 = col_character(),
                          size_gb = col_character())
  ) %>% keep_largest()
  table_rows   <- bind_rows(table_rows, raw_rows)
  table_totals <- bind_rows(table_totals, bind_rows(raw_parts) %>%
    group_by(across(all_of(group_cols))) %>% summarise(n = sum(n), gb = sum(gb), .groups = "drop"))
}

# Groups in the order of section 5 (folder, then outcome), the most files first.
table_totals <- table_totals %>%
  mutate(outcome = factor(outcome, levels = share_levels),
         group = sprintf("%s%s \u00b7 %s: %s file(s), %s%s",
                         if (between_mode) paste0(side, " \u00b7 ") else "", outcome, type, fmt_files(n), fmt_size(gb),
                         ifelse(n > table_cap, sprintf(" (the %s largest shown)", fmt_files(table_cap)), ""))) %>%
  arrange(side, outcome, desc(n))
print(table_totals %>% select(any_of(if (between_mode) "side"), outcome, type, n, gb), n = Inf)

files_rows <- table_rows %>%
  mutate(outcome = factor(outcome, levels = share_levels)) %>%
  inner_join(table_totals %>% select(all_of(group_cols), group), by = group_cols) %>%
  mutate(group = factor(group, levels = table_totals$group)) %>%
  arrange(group, desc(size_bytes)) %>%
  transmute(group, file = sub("^.*\\\\", "", original_path), folder = rel_dir(original_path),
            size_mb = size_bytes / 2^20, modified, reason, detail, keeper_path, md5, original_path)
t_files <- files_table(
  files_rows,
  title    = "Files per outcome and file type",
  subtitle = sprintf(paste0("Click a group to see its files; sort or filter any column, or search them all. ",
                            "\"Kept copy\": where the copy of a moved file stays. %s\n%s"),
                     keeper_rule(), basename(plan_path)),
  group_name = if (between_mode) "Folder \u00b7 outcome \u00b7 file type" else "Outcome \u00b7 file type"
)
print(t_files)
export_table(t_files, "quarantine_files")

# ---- 7. Files to isolate with archive (input for archive_old_files_V2.py) ---------
# Writes the rows of the raw listing chosen by `isolate` (below) to
# <output_folder>\isolate_raw.csv - unchanged, as text, so it is a valid raw
# listing - and prints the archive commands that move exactly those files to
# <root>\move_to_archive (with notes, md5 verify and undo). Nothing is moved
# here: run the commands, and review the archive plan before its execute.
# Pipeline notes are never selected: archive moves them only along with a
# folder it empties.
#
# isolate: which files, chosen with the words of the section 6 table.
# NULL = this section does nothing.
# A selection is a list of filters, each optional (left out = any value):
#   side     a between folder, as in the table ("2023_fromPdrive"; between mode only)
#   outcome  part of an outcome: "moved", "keeper", "skipped", "no copy", "unique"
#   types    file types as in the table: ".zip", "(no extension)", ...
#   reasons  the table's Reason column: "BELOW_MIN_SIZE", "EXCLUDED_PATTERN", ...
#            ("" = rows without a reason, e.g. every file outside the plan)
# How filters combine:
#   - several values in ONE filter       -> OR:  types = c(".zip", ".fcs") = .zip OR .fcs
#   - different filters in ONE selection -> AND: side AND outcome AND types AND reasons
#   - several selections (a list of them) -> OR:  a file is picked if it matches ANY selection
# The selections and their combination are printed before anything is written.
# e.g. one selection: the .zip files of 2023_fromPdrive that have no copy in 2023
#   isolate <- list(side = "2023_fromPdrive", outcome = "no copy", types = ".zip")
# e.g. two selections: (those .zip files) OR (any skipped file below the minimum size)
#   isolate <- list(list(side = "2023_fromPdrive", outcome = "no copy", types = ".zip"),
#                   list(outcome = "skipped", reasons = "BELOW_MIN_SIZE"))

isolate <- NULL

if (is.null(isolate)) {
  cat("isolate is NULL: nothing to select.\n")
} else {
  if (is.na(raw_path) || !file.exists(raw_path)) stop(sprintf("isolate needs the raw listing, not found: %s", raw_path))
  filter_names <- c("side", "outcome", "types", "reasons")
  # One selection (a list of named filters) or several (an unnamed list of such lists).
  selections <- if (!is.null(names(isolate))) list(isolate) else isolate
  if (length(selections) == 0) stop("isolate is empty: give one selection, a list of them, or NULL.")
  pick <- function(given, choices, what, n) {  # case-insensitive; outcome by part of its name
    if (is.null(given)) return(choices)
    unique(unlist(lapply(tolower(given), function(g) {
      h <- if (what == "outcome") choices[grepl(g, tolower(choices), fixed = TRUE)] else choices[tolower(choices) == g]
      if (length(h) == 0) {
        stop(sprintf("isolate selection %d: %s '%s' matches none of: %s", n, what, g,
                     paste(sprintf("'%s'", choices), collapse = ", ")))
      }
      h
    })))
  }
  selections <- lapply(seq_along(selections), function(n) {
    s <- selections[[n]]
    unknown <- setdiff(names(s), filter_names)
    if (is.null(names(s)) || length(unknown) > 0) {
      stop(sprintf("isolate selection %d: unknown filter(s) %s; use %s.", n,
                   paste(sprintf("'%s'", unknown), collapse = ", "), paste(filter_names, collapse = ", ")))
    }
    if (!is.null(s$side) && !between_mode) stop(sprintf("isolate selection %d: side needs between_folders (Setup).", n))
    list(sides    = if (between_mode) pick(s$side, between_labels, "side", n) else NA_character_,
         outcomes = pick(s$outcome, share_levels, "outcome", n),
         types    = s$types, reasons = s$reasons,
         text     = paste(c(
           if (between_mode) sprintf("folder %s", paste(if (is.null(s$side)) "any" else s$side, collapse = " OR ")),
           sprintf("outcome %s", if (is.null(s$outcome)) "any" else paste(pick(s$outcome, share_levels, "outcome", n), collapse = " OR ")),
           sprintf("type %s", if (is.null(s$types)) "any" else paste(s$types, collapse = " OR ")),
           sprintf("reason %s", if (is.null(s$reasons)) "any" else paste(sprintf("'%s'", s$reasons), collapse = " OR "))),
           collapse = "  AND  "))
  })
  # A file matches a selection if it passes all of its filters (AND), and is
  # picked if it matches any selection (OR).
  match_one <- function(s, side, outcome, type, reason) {
    (if (between_mode) side %in% s$sides else TRUE) & outcome %in% s$outcomes &
      (is.null(s$types) | tolower(type) %in% tolower(s$types)) &
      (is.null(s$reasons) | reason %in% s$reasons)
  }
  matches <- function(side, outcome, type, reason) {
    Reduce(`|`, lapply(selections, match_one, side = side, outcome = outcome, type = type, reason = reason)) &
      type != "pipeline note"
  }
  cat("Selecting the files that match", if (length(selections) > 1) "ANY of these selections (OR):\n" else "this selection:\n")
  for (n in seq_along(selections)) cat(sprintf("  %d. %s\n", n, selections[[n]]$text))

  # Plan rows: chosen by path. Rows outside the plan: by md5 (not in the plan).
  sel_plan <- read_csv_chunked(
    plan_path,
    DataFrameCallback$new(function(x, pos) {
      side <- if (between_mode) plan_side(x$original_path) else NA_character_
      keep <- matches(side, outcome_of(x$action), file_type(x$original_path), x$reason)
      tibble(key = tolower(x$original_path[keep]), action = x$action[keep])
    }),
    chunk_size = chunk_rows, na = character(),
    col_types = cols_only(action = col_character(), reason = col_character(), original_path = col_character())
  )
  plan_md5 <- unique(plan$md5[plan$md5 != ""])
  isolate_path <- file.path(output_folder, "isolate_raw.csv")
  if (file.exists(isolate_path)) file.remove(isolate_path)
  written <- 0; written_gb <- 0; found_plan <- 0
  read_csv_chunked(
    raw_path,
    SideEffectChunkCallback$new(function(x, pos) {
      in_plan <- x$md5 != "" & x$md5 %in% plan_md5
      side    <- if (between_mode) plan_side(x$path) else NA_character_
      chosen  <- ifelse(in_plan, tolower(x$path) %in% sel_plan$key,
                        matches(side, share_levels[4], file_type(x$path), ""))
      found_plan <<- found_plan + sum(chosen & in_plan)
      written    <<- written + sum(chosen)
      written_gb <<- written_gb + sum(suppressWarnings(as.numeric(x$size_gb[chosen])), na.rm = TRUE)
      if (pos == 1 || any(chosen)) write_csv(x[chosen, ], isolate_path, append = pos > 1, na = "")
    }),
    chunk_size = chunk_rows, col_types = cols(.default = col_character()), na = character()
  )
  cat(sprintf("Selected: %s file(s), %s -> %s\n", fmt_files(written), fmt_size(written_gb), isolate_path))
  if (found_plan < nrow(sel_plan)) {
    warning(sprintf("%s selected plan row(s) are not in the raw listing (a listing of another scan?); they're left out.",
                    fmt_files(nrow(sel_plan) - found_plan)))
  }
  if (any(sel_plan$action == "KEEP")) {
    warning(sprintf(paste0("%s selected file(s) are keepers: archiving them removes the copy this quarantine plan ",
                           "keeps, so its execute would skip those groups (KEEPER_MISSING)."),
                    fmt_files(sum(sel_plan$action == "KEEP"))))
  }
  if (written > 0) {
    win <- function(p) normalizePath(p, winslash = "\\", mustWork = FALSE)
    archive_out <- win(file.path(output_folder, "isolate_archive"))
    cat(paste0(
      "\nNext, in the Digital-Diogenes folder (set the label; review the plan before execute):\n",
      sprintf("  python archive_old_files_V2.py plan --root \"%s\" --output \"%s\" --raw-csv \"%s\" --before 2100-01-01 --categories all --archive-label <LABEL>\n",
              root, archive_out, win(isolate_path)),
      sprintf("  python archive_old_files_V2.py execute --plan \"%s\\archive_plan_<timestamp>.csv\"\n", archive_out),
      "The archive plan lists the folders of these files as FOLDER_EMPTIED (it only sees this selection);\n",
      "execute checks each folder and keeps every one that still holds other files (FOLDER_KEPT).\n"
    ))
  } else {
    cat("Nothing matched: check the filters against the groups of the section 6 table.\n")
  }
}
