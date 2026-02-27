# Rsync Statistics Visualizer
## Usage & Configuration Guide

This repository provides a **robust, reproducible rsync logging and normalization pipeline**.

The design goal is:

> **Always produce raw rsync logs first**
> → **Optionally normalize them later or immediately**

Everything has been tested with following version of rsync:
```
> rsync --version
rsync  version 3.2.7  protocol version 31
```
---

## Table of Contents

- [Core Components](#core-components)
- [Shared Configuration (`rsync.conf`)](#shared-configuration-rsyncconf)
  - [Rsync Source and Destination (optional)](#rsync-source-and-destination-optional)
  - [Runner Mode](#runner-mode)
  - [Normalizer Mode](#normalizer-mode)
  - [Log Directory](#log-directory)
  - [Normalization Output](#normalization-output)
- [Rsync Defaults and Guarantees](#rsync-defaults-and-guarantees)
- [Using `rsync_runner.sh`](#using-rsync_runnersh)
  - [Basic Usage (Log Only)](#basic-usage-log-only)
  - [Runner with Immediate Normalization](#runner-with-immediate-normalization)
  - [Passing additional rsync arguments](#passing-additional-rsync-arguments)
  - [Remote Synchronization over SSH](#remote-synchronization-over-ssh)
- [Using rsync_normalize.sh](#using-rsync_normalizesh)
  - [Log format requirements](#log-format-requirements)
  - [Normalize latest Log File](#normalize-latest-log-file)
  - [Normalize multiple existing Log Files](#normalize-multiple-existing-log-files)
- [Error Handling](#error-handling)
- [Typical workflows](#typical-workflows)
  - [Local sync with later normalization](#local-sync-with-later-normalization)
  - [Remote sync with immediate normalization](#remote-sync-with-immediate-normalization)
  - [Automated or CI usage](#automated-or-ci-usage)


## Core Components
The system consists of **three core components**:

`rsync_runner.sh`
- Runs `rsync`
- Produces timestamped log files
- Can optionally trigger normalization

`rsync_normalize.sh`
- Parses rsync logs files
- Produces normalized JSON Lines (`.jsonl`)
- Requires timestamped log lines
- Refuses to normalize invalid logs

`rsync.conf`
- Shared configuration file for both scripts
- Defines **defaults only**
- CLI arguments always override config values


## Shared Configuration (`rsync.conf`)

The file `rsync.conf` is sourced by **both scripts** and defines default behavior.

### Rsync Source and Destination (optional)

```bash
RSYNC_SOURCE="/data/source/"
RSYNC_DEST="/data/destination/"
```

- Optional defaults
- Can be overridden via CLI arguments to rsync_runner.sh
- Put here **absolute paths**

### Runner Mode

```bash
RSYNC_MODE="normalize"   # normalize | log_only
```

- `log_only` runs rsync and writes a log file
- `normalize` runs rsync and immediately normalize the log

### Normalizer Mode

```bash
NORMALIZE_MODE="latest"           # latest | all
```

- `latest` only latest .log file in a directory is normalized
- `all` all .log files in a directory are noralized
### Log Directory

```bash
RSYNC_LOG_DIR="logs"
```

- Directory where timestamped rsync logs are written
- Automatically created if missing

Example log filename: `run_rsync_2025-12-08T14-15-18Z.log`

### Normalization Output

```bash
NORMALIZED_OUTPUT_DIR="./data"
```

- Target directory for normalized JSON output.
- Location must be configured same as in logstash config

Example normalized filename: `norm_rsync_2025-12-08T14-15-18Z.jsonl`

## Rsync Defaults and Guarantees

The runner **always** executes rsync with:

```bash
-aHvP --stats
```

This guarantees:
- recursion
- progress output
- human-readable sizes
- consistent statistics
- compatibility with the normalizer

These defaults **cannot be disabled**.

Additional rsync arguments may be **appended**, never replaced.

## Using `rsync_runner.sh`

### Basic Usage (Log Only)

With CLI arguments: (overrides the defaults from `rsync.conf`)
```bash
./scripts/rsync_runner.sh /source/path /destination/path
```

With using the defaults from `rsync.conf`:
```bash
./scripts/rsync_runner.sh
```

Result:

- rsync is executed with selected source and destination
- Output is written to a timestamped log file
```bash
rsync_runner_logs/run_rsync_<timestamp>.log
```
- No normalization is performed


### Runner with Immediate Normalization

For immediate normalization change the runner mode to `normalize` or use the argument `-m normalize`

```bash
RSYNC_MODE="normalize"
```

Then run
```bash
./scripts/rsync_runner.sh #with or without additional arguments
```

Or run
```bash
./scripts/rsync_runner.sh -m normalize /source/path /destination/path
```

Result:

- rsync is executed with selected source and destination
- Output isdirectly normalized and stored in
```bash
data/norm_rsync_<timestamp>.jsonl
```

### Passing additional rsync arguments

Extra rsync arguments are passed after `--`:
```bash
scripts/rsync_runner.sh /source /dest -- --delete --exclude "*.tmp"
```

Final rsync command internally becomes
```bash
rsync -aHvP --stats --delete --exclude "*.tmp" /source /dest
```
### Remote Synchronization over SSH

Example:
- target machine: `<user>@<machine name> (IP: 192.168.163.131)`

```bash
scripts/rsync_runner.sh /home/data/source/ "<user>@192.168.163.131:/home/documents/target/" -- -e "ssh"
```

Authentication:
- rsync uses **SSH**
- recommended: SSH key authentication (`ssh-keygen`,`ssh-copy-id`)


## Using rsync_normalize.sh

### Log format requirements
Normalization **requires** that every non-empty log line starts with:
```bash
YYYY-MM-DDTHH:MM:SSZ
```
If a log file does not meet this requirement:
- normalization fails
- script exits with an error
- user is told the log is not ready
This prevents silent data corruption.

### Normalize latest Log File
```bash
./scripts/rsync_normalize.sh
```

- log file must be in correct format (generated by rsync_runner.sh)
- log file must be stored in `rsync_runner_logs/`

### Normalize an existing Log File
```bash
./scripts/rsync_normalize.sh rsync_runner_logs/run_rsync_2025-12-08T14-15-18Z.log
```

- log file must be in correct format (generated by rsync_runner.sh)

### Normalize multiple existing Log Files
```bash
./scripts/rsync_normalize.sh -m all rsync_runner_logs/
```

- just give a directory as argument or configure it like this in rsync.conf
- log files must be in correct format (generated by rsync_runner.sh)

## Error Handling

`rsync_runner.sh`
- returns **exact rsync exit code**
- logs are written even if `rsync` fails

`rsync_normalize.sh`
- exits non-zero on:
    - missing timestamps
    - invalid filenames
    - missing logs
- never produces partial JSON output

Should you encounter any permission denied like errors like:
```
mktemp: failed to create file via template ‘rsync-statistics-visualizer/data/.tmp.norm_rsync_2026-01-07T00-15-43Z.XXXXXX’: Permission denied
```
ensure the user running the scripts has write access to the data and rsync_runner_logs directories.

## Typical workflows

### Local sync with later normalization
```bash
scripts/rsync_runner.sh /src /dst
scripts/rsync_normalize.sh
```

## Remote sync with immediate normalization
```bash
scripts/rsync_runner.sh -m normalize /src "user@host:/dst" -- -e ssh
```

## Automated or CI usage

- deterministic filenames
- stable JSON schema
- no environment dependencies
- safe to run repeatedly


