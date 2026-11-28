# Address of the published synapse snapshots

Returns the https address that synapse snapshots (and files derived from
them) are published at, as used by
[`aedes_download_snapshot()`](aedes_download_snapshot.md).

## Usage

``` r
aedes_snapshot_url()
```

## Value

A character string.

## Details

The address is the `aedes.snapshot_url` option when set. Otherwise it is
the standard one, whose folder name is a hash of the L2 ids of a fixed
root id, so working it out needs access to the aedes CAVE datastack
(done once a session).

## Examples

``` r
if (FALSE) { # \dontrun{
jsonlite::fromJSON(file.path(aedes_snapshot_url(), "status.json"))
} # }
```
