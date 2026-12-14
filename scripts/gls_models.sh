# Sourced by run_gls.sh and sweep.sh.
# gls_models <outdir> <netlist>...  sets the array GLS_MODELS to the SkyWater
# functional model files for every cell the netlists use, plus a generated
# file of thin wrappers: the models describe cells without a size suffix
# (nand2), but netlists use sized cells (nand2_1).
gls_models() {
    local outdir=$1; shift
    local cells c f inst base ports p dir wrap=$outdir/sized_cells.v
    mkdir -p "$outdir"
    GLS_MODELS=()
    cells=$(grep -ho 'sky130_fd_sc_hd__[a-z0-9]*_[0-9]*' "$@" \
            | sed -E 's/^sky130_fd_sc_hd__//; s/_[0-9]+$//' | sort -u)
    for c in $cells; do
        f="pdk/sc_hd/cells/$c/sky130_fd_sc_hd__$c.functional.v"
        [[ -f "$f" ]] || { echo "no model for $c"; return 1; }
        GLS_MODELS+=("$f")
    done
    : > "$wrap"
    for inst in $(grep -ho 'sky130_fd_sc_hd__[a-z0-9]*_[0-9]*' "$@" | sort -u); do
        base=${inst%_*}
        f="pdk/sc_hd/cells/${base#sky130_fd_sc_hd__}/$base.functional.v"
        ports=$(awk "/^module $base /,/\\);/" "$f" | tr -d ' ;()' | tr ',' '\n' | sed '1s/.*(//' \
                | grep -v "^module" | grep -v '^$')
        {
            echo "module $inst ($(echo $ports | tr ' ' ','));"
            for p in $ports; do
                dir=$(grep -E "^\s*(input|output)\s+$p\s*;" "$f" | awk '{print $1}')
                echo "    $dir $p;"
            done
            echo "    $base base ($(for p in $ports; do printf '.%s(%s),' "$p" "$p"; done | sed 's/,$//'));"
            echo "endmodule"
        } >> "$wrap"
    done
    GLS_MODELS+=("$wrap")
}
