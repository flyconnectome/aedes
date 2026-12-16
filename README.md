
<!-- README.md is generated from README.Rmd. Please edit that file -->

<!-- devtools::build_readme() is a good way to build this -->

<a href="man/figures/aedes-coconut-hex.png"><img src="man/figures/aedes-coconut-200.png" align="right" alt="An Aedes aegypti mosquito sipping coconut milk on a starry purple background. See coconatfly and natverse links for the significance of this image." /></a>

# aedes

<!-- badges: start -->

[![docs](https://github.com/flyconnectome/aedes/actions/workflows/pkgdown.yaml/badge.svg)](https://github.com/flyconnectome/aedes/actions/workflows/pkgdown.yaml)
[![natverse](https://img.shields.io/badge/natverse-Part%20of%20the%20natverse-a241b6)](https://natverse.github.io)
[![Lifecycle:
experimental](https://img.shields.io/badge/lifecycle-experimental-orange.svg)](https://lifecycle.r-lib.org/articles/stages.html#experimental)
[![R-CMD-check](https://github.com/flyconnectome/aedes/actions/workflows/R-CMD-check.yaml/badge.svg)](https://github.com/flyconnectome/aedes/actions/workflows/R-CMD-check.yaml)
[![DOI](https://zenodo.org/badge/1158445072.svg)](https://zenodo.org/badge/latestdoi/1158445072)
<!-- badges: end -->

The **aedes** package provides programmatic access to the in progress
*Aedes aegypti* connectome dataset. It integrates with
[coconatfly](https://natverse.org/coconatfly) and the wider
[natverse](https://natverse.org/) ecosystem. We recommend that you use
the [coconatfly](https://natverse.org/coconatfly) package where possible
in order to ensure a uniform experience across different insect
connectome datasets and sophisticated out of the box analyses.

Note that this dataset is still in an early state of proofreading and
annotation and access is currently in a limited pre-release testing
phase as we develop a robust community and infrastructure.

## Implementation Details

The package is delivered as a thin wrapper around
[fafbseg](https://natverse.org/fafbseg) with optional
registration for [coconatfly](https://natverse.org/coconatfly). This
will be familiar to users of the
[fancr](https://github.com/flyconnectome/fancr) and
[bancr](https://github.com/flyconnectome/bancr) packages.

As a CAVE package you must have access and an appropriate token
recorded. Metadata for this project is stored in a seatable
web-accessible database accessed via `fafbseg::flytable_*` functions
which are wrapped by this package.

CAVE datasets have a concept of the active `materialisation version`
which defines the state of the segmentation used for analysis.
Alternatively a `timestamp` can be specified to allow an exact point in
time to be used.

## Installation

The package must be installed from github:

``` r
if (!requireNamespace("natmanager", quietly = TRUE)) {
  install.packages("natmanager")
}
natmanager::install(pkgs = "flyconnectome/aedes")
```

You also need to do some additional one time setup.

Access to the segmentation / connectivity information is via CAVE. We
use the python CAVE client under the hood and this must be installed via
`simple_python()`. Authentication is via a token, which is typically
shared across CAVE projects (e.g. flywire, FANC, BANC etc). You can make
a new one linked to the email address authorised to access web resources
via neuroglancer.

In order to start using flytable, you must get an API token. There
doesn’t seem to be a convenient way to do this from the seatable web
interface but you can get one by calling `flytable_set_token()` with
your flytable user and password. This should be a once only step.
Thereafter you should have a `FLYTABLE_TOKEN` environment variable set
in your `.Renviron` file.

``` r
# required 
fafbseg::simple_python()

# Will open browser to get new token
fafbseg::flywire_set_token()
# Writes a known token to correct location
fafbseg::flywire_set_token("2f88e16c4f21bfcb290b2a8288c05bd0")

fafbseg::flytable_set_token()
```

## Setup for coconatfly

We recommend using coconatfly for most analysis. At the moment you must
tell coconatfly about the aedes dataset once per R session.

``` r
library(aedes)
library(coconatfly)

# once per session
register_aedes_coconat()
```

## Examples

``` r
library(dplyr)

# 1) List neurons with class ALPN
alpn_meta <- cf_meta(cf_ids(aedes = "/class:ALPN"))
alpn_meta %>% count(subclass, subsubclass)
#>   subclass subsubclass   n
#> 1     ALPN      BI_MUL  21
#> 2     ALPN      BI_UNI   8
#> 3     ALPN      II_MUL 214
#> 4     ALPN      II_UNI 329
#> 5     ALPN        <NA>   1
```

Select a smaller set of PN neurons with type matching G2X

``` r
gpn_ids <- cf_meta(cf_ids(aedes = "/type:G2[0-9].*PN"))
#> Updating 73 ids
gpn_meta <- cf_meta(gpn_ids)
#> Updating 73 ids
gpn_meta %>% count(type, side) %>% tidyr::spread(side, n)
#>        type L  R
#> 1   G20_lPN 2  2
#> 2   G21_lPN 3  3
#> 3  G22_adPN 1  1
#> 4   G23_lPN 3  3
#> 5   G24_lPN 2  2
#> 6   G25_lPN 1  1
#> 7   G26_lPN 1  1
#> 8  G27_adPN 1  1
#> 9  G28_adPN 1  1
#> 10 G29_adPN 1  1
#> 11 G29_lvPN 1 NA
```

Now we can cluster by connectivity. This depends on partner neurons
having some kind of identity recorded, typically via the type column
(the default) or the numeric group column (which is often set even when
a formal type has not been proposed). At the time of writing PN input
partners (ORNs) are well typed but downstream partners less so. So let’s
just use input partners and also restrict to neurons that have already
been typed with n=2 neurons in the type so that we have a small plot.

``` r
gpn_meta %>% 
  add_count(type) %>% 
  filter(n==2) %>% 
  cf_cosine_plot(partners = 'in')
#> Updating 73 ids
#> Updating 73 ids
#> Warning in coconat::partner_summary2adjacency_matrix(x[["inputs"]], inputcol =
#> groupcol, : Dropping: 942/1323 neurons representing 12328/27228 synapses due to
#> missing ids!
#> Updating 73 ids
```

<img src="man/figures/README-unnamed-chunk-4-1.png" alt="" width="100%" />

There are a wealth of options for the clustering. You can select input
partners only or using the group column rather than type for defining
the neuron-type connectivity matrix. You can turn off partner grouping
(which can actually work better in some circumstances when there is
limited partner type information available) but you will not be able to
co-cluster L and R homologues.

``` r
cf_cosine_plot(gpn_ids, heatmap = T, partners = 'in')
cf_cosine_plot(gpn_ids, heatmap = T, partners = 'in', group = 'group')
cf_cosine_plot(gpn_ids, heatmap = T, partners = 'in', group = FALSE)
```

The default threshold setting of 5 synapse may be a little restrictive
for this dataset where synapses counts seem to be low (even without
considering proofreading).

``` r
cf_cosine_plot(gpn_ids, heatmap = T, partners = 'in', group = FALSE, threshold = 2)
#> Updating 73 ids
#> Updating 73 ids
#> Warning in fafbseg::cam_meta(ids = ids, ignore.case = ignore.case, fixed = fixed, : Dropping 1 rows containing duplicate root_ids!
#> You can inspect all 2 rows with duplicate ids by doing:
#> attr(df, 'duprows')
#> on your returned data frame (replacing df as appropriate).
#> Updating 73 ids
```

<img src="man/figures/README-unnamed-chunk-6-1.png" alt="" width="100%" />

## Mapping between fly and mosquito brains

`xform_aedes()` maps neurons, meshes and points between *Aedes* space and
FlyWire, or any fly template brain the natverse can bridge to. The transform
was built from cognate neurons, i.e. cell types identified in both datasets
(see [2025aedes](https://github.com/flyconnectome/2025aedes)).

```r
# FlyWire neurons (nm) into Aedes space
fly_in_aedes <- xform_aedes(flywire_neurons, sample = "FlyWire", reference = "aedes")
# Aedes neurons into the JRC2018F fly template
aedes_in_jrc <- xform_aedes(aedes_neurons, sample = "aedes", reference = "JRC2018F")
```

The FAFB neuropils (left) and the EPG neurons of the central complex (right),
warped from FlyWire into *Aedes* space:

<img src="man/figures/xform-fafbnp-fafb2aedes.gif" width="49%" alt="FAFB neuropils moving from an affine-only alignment to their warped position in Aedes space" /> <img src="man/figures/xform-epg-fafb2aedes.gif" width="49%" alt="FlyWire EPG neuron meshes warping onto their Aedes counterparts" />

## Notes

- Access to the Aedes segmentation depends on your CAVE dataset
  permissions.
- Some functions require access to the FlyTable
