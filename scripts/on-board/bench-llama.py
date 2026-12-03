#!/usr/bin/env python3
"""Benchmark llama.cpp on the Nano at a fixed GPU clock and log what the board does meanwhile.
Installed in the image as jetson-bench-llama. Needs root (devfreq and sensors).

  jetson-bench-llama --label 921 --gpu-mhz 921.6 --bin ~/llama --models ~/models [--reps 3] [--out results.json]
  jetson-bench-llama --label auto --gpu-mhz auto ...      (leave the ondemand governor alone)

For every model it runs `llama-bench -ngl 99 -p 128 -n 32 -r REPS`, with a sampler thread reading, twice a second:
GPU clock, the 5 V input rail (mV, mA, so also W), CPU/GPU temperature and the fan PWM.
The clock is pinned by setting the devfreq min_freq to the requested step (max_freq is the supply cap, see
/etc/jetson-nano/power.conf); the previous min_freq is restored on exit.
"""
import argparse, glob, json, os, statistics, subprocess, sys, threading, time

DEVFREQ = "/sys/class/devfreq/57000000.gpu"


def rd(path, default=None):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def wr(path, value):
    with open(path, "w") as f:
        f.write(str(value))


def hwmon(name):
    for d in glob.glob("/sys/class/hwmon/hwmon*"):
        if rd(d + "/name") == name:
            return d
    return None


def ina_channel(ina):
    """channel whose label says the 5 V input (falls back to channel 1)"""
    for i in range(1, 4):
        lab = (rd("%s/in%d_label" % (ina, i), "") or "").lower()
        if "5v" in lab or "input" in lab or "vdd_in" in lab:
            return i
    return 1


class Sampler(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True)
        self.stop = threading.Event()
        self.rows = []
        self.ina = hwmon("ina3221")
        self.ch = ina_channel(self.ina) if self.ina else None
        self.fan = hwmon("pwmfan")
        self.zones = {rd(z + "/type"): z for z in glob.glob("/sys/class/thermal/thermal_zone*")}

    def sample(self):
        row = {"t": time.time(), "gpu_mhz": int(rd(DEVFREQ + "/cur_freq", "0")) / 1e6,
               "gpu_max_mhz": int(rd(DEVFREQ + "/max_freq", "0")) / 1e6}
        if self.ina:
            mv = int(rd("%s/in%d_input" % (self.ina, self.ch), "0"))
            ma = int(rd("%s/curr%d_input" % (self.ina, self.ch), "0"))
            row.update(mv=mv, ma=ma, w=mv * ma / 1e6)
        for k in ("cpu-thermal", "gpu-thermal"):
            if k in self.zones:
                row[k] = int(rd(self.zones[k] + "/temp", "0")) / 1000
        if self.fan:
            row["fan_pwm"] = int(rd(self.fan + "/pwm1", "0"))
        return row

    def run(self):
        while not self.stop.is_set():
            self.rows.append(self.sample())
            self.stop.wait(0.5)


def summarize(rows, key):
    v = [r[key] for r in rows if key in r]
    return None if not v else {"min": round(min(v), 2), "avg": round(statistics.mean(v), 2), "max": round(max(v), 2)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", required=True)
    ap.add_argument("--gpu-mhz", default="auto", help="e.g. 614.4 or 921.6, or 'auto'")
    ap.add_argument("--bin", default=os.path.expanduser("~/llama"), help="directory with llama-bench")
    ap.add_argument("--models", default=os.path.expanduser("~/models"))
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--out", default=None)
    a = ap.parse_args()
    if os.geteuid() != 0:
        sys.exit("run as root (sudo)")

    old_min = rd(DEVFREQ + "/min_freq")
    if a.gpu_mhz != "auto":
        hz = int(round(float(a.gpu_mhz) * 1e6))
        if hz > int(rd(DEVFREQ + "/max_freq")):
            sys.exit("%s MHz is above the cap (max_freq %s); raise SUPPLY_W / GPU_MAX_HZ in /etc/jetson-nano/power.conf"
                     % (a.gpu_mhz, rd(DEVFREQ + "/max_freq")))
        wr(DEVFREQ + "/min_freq", hz)
    env = dict(os.environ, LD_LIBRARY_PATH=a.bin + ":/opt/cuda/lib64")
    results = {"label": a.label, "gpu_mhz": a.gpu_mhz, "reps": a.reps, "models": {}}
    try:
        for model in sorted(glob.glob(a.models + "/*.gguf")):
            name = os.path.basename(model)
            s = Sampler(); s.start()
            p = subprocess.run([a.bin + "/llama-bench", "-m", model, "-ngl", "99", "-p", "128", "-n", "32",
                                "-r", str(a.reps), "-o", "json"], capture_output=True, text=True, env=env)
            s.stop.set(); s.join()
            try:
                j = json.loads(p.stdout[p.stdout.index("["):])
            except ValueError:
                print("%s: llama-bench failed:\n%s" % (name, p.stderr[-600:]), file=sys.stderr)
                results["models"][name] = {"error": p.stderr[-300:]}
                continue
            r = {"size_mib": round(j[0]["model_size"] / 2**20, 1)}
            for e in j:
                key = "pp128" if e["n_prompt"] else "tg32"
                r[key] = {"tok_s": round(e["avg_ts"], 2), "stddev": round(e["stddev_ts"], 2)}
            r["during_run"] = {k: summarize(s.rows, k) for k in
                               ("gpu_mhz", "gpu_max_mhz", "mv", "ma", "w", "cpu-thermal", "gpu-thermal", "fan_pwm")}
            results["models"][name] = r
            print("%-42s pp128 %6.1f  tg32 %5.2f   GPU %s MHz  input %s W min %s mV  GPU %s C" % (
                name, r["pp128"]["tok_s"], r["tg32"]["tok_s"], r["during_run"]["gpu_mhz"]["avg"],
                r["during_run"]["w"]["avg"] if r["during_run"]["w"] else "?",
                r["during_run"]["mv"]["min"] if r["during_run"]["mv"] else "?",
                r["during_run"]["gpu-thermal"]["max"]), flush=True)
    finally:
        if old_min is not None:
            try:
                wr(DEVFREQ + "/min_freq", old_min)
            except OSError:
                pass
    if a.out:
        with open(a.out, "w") as f:
            json.dump(results, f, indent=1)
    print("done:", a.label)


if __name__ == "__main__":
    main()
