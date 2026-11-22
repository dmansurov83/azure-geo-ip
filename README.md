# azure-geo-ip

A ready-to-use `azure.dat` GeoIP dataset built from [Microsoft Azure Service Tags](https://www.microsoft.com/download/details.aspx?id=56519), formatted as a protobuf `GeoIP` file for **v2rayA / Xray** routing rules.

Each Azure Service Tag becomes a "country code": the tag name is uppercased, non-alphanumeric characters become dashes, and the result is prefixed with `AZURE-`. You can then route traffic with ordinary `geoip:` rules:

| Service Tag        | Code in `azure.dat`    |
| ------------------ | ---------------------- |
| `AzureCloud`       | `AZURE-AZURECLOUD`     |
| `Storage`          | `AZURE-STORAGE`        |
| `Sql`              | `AZURE-SQL`            |
| `Sql.WestEurope`   | `AZURE-SQL-WESTEUROPE` |

Example routing rule:

```json
{ "type": "field", "outboundTag": "direct", "ip": ["geoip:azure-storage"] }
```

## Files

| File                    | Purpose                                                          |
| ----------------------- | ---------------------------------------------------------------- |
| `azure.dat`             | Generated GeoIP dataset (protobuf), refreshed automatically      |
| `azure.srs`             | All prefixes as one sing-box rule-set (binary), for Hiddify      |
| `srs/`                  | One sing-box rule-set per Service Tag (`srs/storage.srs`, ...)   |
| `update-azure-dat.sh`   | POSIX shell script that downloads Service Tags and builds them   |

## Hiddify / sing-box

`azure.srs` is the whole Service Tags address space (all tags, IPv4 and IPv6) as a single compiled sing-box rule-set. Reference it from a rule-set entry and route it where you want:

```json
{
  "route": {
    "rule_set": [
      {
        "type": "remote",
        "tag": "azure",
        "format": "binary",
        "url": "https://raw.githubusercontent.com/dmansurov83/azure-geo-ip/main/azure.srs",
        "download_detour": "direct"
      }
    ],
    "rules": [
      { "rule_set": "azure", "outbound": "direct" }
    ]
  }
}
```

Remote rule-sets are re-downloaded at startup; with `"experimental": { "cache_file": { "enabled": true } }` the copy is kept on disk. Alternatively save the file locally and use `"type": "local", "path": "azure.srs"` instead of `url`.

### Per-tag rule-sets

Rules inside one rule-set are OR-ed, so a single tag cannot be picked out of `azure.srs`. Every Service Tag has its own file in `srs/`, named like the `azure.dat` code but lowercase and without the `AZURE-` prefix:

| Service Tag         | Rule-set                    |
| ------------------- | --------------------------- |
| `Storage`           | `srs/storage.srs`           |
| `Sql.WestEurope`    | `srs/sql-westeurope.srs`    |
| `AzureCloud`        | `srs/azurecloud.srs`        |

```json
{ "type": "remote", "tag": "azure-storage", "format": "binary",
  "url": "https://raw.githubusercontent.com/dmansurov83/azure-geo-ip/main/srs/storage.srs" }
```

## Automatic updates

`.github/workflows/update-azure-dat.yml` runs on the **1st and 15th of every month** (i.e. roughly every two weeks) and on demand via *Actions → Update azure.dat → Run workflow*. It re-downloads the latest Service Tags, rebuilds `azure.dat`, `azure.srs` and `srs/`, and commits them back to `main` only when the content actually changed.

To use the datasets without building them yourself, just pull the files:

```sh
curl -fsSLO https://raw.githubusercontent.com/dmansurov83/azure-geo-ip/main/azure.dat
curl -fsSLO https://raw.githubusercontent.com/dmansurov83/azure-geo-ip/main/azure.srs
```

## Building locally

Requires a POSIX shell with `awk`, `sort` and either `curl` or `wget`; building `.srs` additionally needs [sing-box](https://github.com/SagerNet/sing-box/releases) 1.8+ on `PATH` (or `SING_BOX=/path/to/sing-box`).

```sh
# all Service Tags -> ./azure.dat
./update-azure-dat.sh

# .dat plus a sing-box rule-set for Hiddify
./update-azure-dat.sh --srs azure.srs

# .dat, the combined rule-set and one file per tag in ./srs
./update-azure-dat.sh --srs azure.srs --srs-dir srs

# only SQL and Storage tags
./update-azure-dat.sh --tags 'Sql.*,Storage.*' --srs azure-storage.srs

# from an already downloaded ServiceTags JSON
./update-azure-dat.sh --file ServiceTags_Public_latest.json --output azure.dat
```

`--tags` accepts a comma-separated list of glob patterns matched against Service Tag names: `*` (all tags, default), `Sql.*`, `Sql.*,Storage.WestEurope`. With `--srs-dir` the pattern also limits which per-tag files are written, and files of tags that no longer match are removed from the directory.

Run `./update-azure-dat.sh --help` for the full option list and environment variables (`SOURCE_URL`, `TAGS`, `OUTPUT`, `SRS`, `SRS_DIR`, `SING_BOX`).

## Notes

- The datasets are generated, not hand-edited: changes should come from the pipeline or from running the script.
- `azure.dat` is about 1.5 MB; Azure publishes updated Service Tags roughly monthly and the schedule above keeps it current.
- `srs/` holds one small rule-set per tag (about 190 bytes on average, 650 KB for all of them). Compiling them takes a few minutes, since sing-box is invoked once per file.
- Azure Service Tags data is published by Microsoft and remains subject to Microsoft's terms. This repository only redistributes the converted form.

## License

The script in this repository is released under the MIT License. The underlying Service Tags data belongs to Microsoft.
