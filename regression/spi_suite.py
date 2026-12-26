# Native SPI regression matrix.
def cases(seeds):
    # Shared RTL sources.
    common = ["{root}/rtl/reset_sync.sv", "{root}/rtl/spi_master.sv"]
    checker = "{root}/tb/spi_protocol_checker.sv"
    result = []

    def add(name, top, params, seed, expected="PASS", required=None, coverage=()):
        # Select testbench sources.
        src = common + (["{root}/rtl/spi_slave.sv"] if top == "tb_spi_loopback" else [])
        build = ["iverilog", "-g2012", "-Wall", "-s", top]
        for param, value in params.items():
            build += ["-P", f"{top}.{param}={value}"]
        build += ["-o", "sim", *src, checker, "{root}/tb/" + top + ".sv"]
        # Enable stimulus trace.
        argv = ["vvp", "-n", "sim", "+reg_trace"] + ([] if seed is None else [f"+seed={seed}"])
        case = dict(name=name, seed=seed, format="spi", compile=build,
                    argv=argv, expect=expected, required_failure=required,
                    coverage_bins=list(coverage), require_seed_echo=seed is not None)
        # Reject partial positive runs.
        if expected == "PASS":
            case["expected_transfers"] = 128 if top == "tb_spi_master" else 280
            case["expected_stimulus_count"] = 133 if top == "tb_spi_master" else 281
        elif name.startswith("reject_"):
            case["expected_returncodes"] = [1]
            case["allowed_error_ids"] = ["SIM"]
        else:
            case["expected_returncodes"] = [0]
        result.append(case)

    # Sweep master settings.
    for div, width, su, hold, idle in [(4,8,4,4,4),(2,8,1,1,1),(3,8,2,5,1),
                                    (5,8,7,3,9),(8,16,1,8,2),(7,12,3,1,6),(2,2,4,4,4)]:
        params = dict(CLK_DIV=div, DATA_W=width, CS_SETUP=su, CS_HOLD=hold, CS_IDLE=idle)
        bins = [f"mode{mode}.{pattern}" for mode in range(4)
                for pattern in ("all0","all1","alternating","other")
                if width != 2 or pattern != "other"] + ["busy_start_ignored","reset_recovered"]
        for seed in [None, *seeds]:
            add(f"master_d{div}_w{width}_s{su}_h{hold}_i{idle}", "tb_spi_master",
                params, seed, coverage=bins)
    # Sweep slave clock settings.
    for div, period, su, hold, width, idle, expected in [
            (4,8,4,4,8,4,"PASS"),(3,8,3,1,8,4,"PASS"),(7,20,7,1,8,4,"PASS"),
            (2,4,3,1,16,4,"PASS"),(17,50,17,4,8,4,"PASS"),
            (2,8,4,4,8,4,"FAIL"),(4,8,2,4,8,4,"FAIL"),(17,50,17,4,8,1,"FAIL")]:
        params = dict(CLK_DIV=div, T_SCLK=period, CS_SETUP=su, CS_HOLD=hold, DATA_W=width, CS_IDLE=idle)
        for seed in ([None,*seeds] if expected=="PASS" else [None]):
            add(f"loop_d{div}_t{period}_s{su}_h{hold}_w{width}_i{idle}", "tb_spi_loopback",
                params, seed, expected, r"(?m)^FAILED: [1-9]\d* errors" if expected=="FAIL" else None)
    # Reject illegal parameters.
    for param, value in [("CLK_DIV",1),("CS_SETUP",0),("CS_SETUP",300),("CS_HOLD",0),("CS_IDLE",256)]:
        add(f"reject_{param}_{value}", "tb_spi_master", {param:value}, None, "FAIL",
            rf"(?m)^FATAL:.*spi_master: {param} must be")
    return result
