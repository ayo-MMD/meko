#!/usr/bin/env python3
"""Launch ELM327-emulator with simulated DTCs for Meko's integration tests.

ELM327-emulator's 'car' scenario reports no trouble codes (`43 00`). This
wrapper fills the emulator's DTC tables before starting it, so the Mode 03 /
Mode 07 parsing path (including ISO-TP multi-frame replies) can be exercised
end-to-end over TCP.

Usage:
    python3 tool/elm327_emulator.py \
        --stored P0143,P0196,P0234,P02CD,P0357,P0A24 \
        --pending P0300 \
        -- -n 35000 -s car

Everything after `--` is passed to ELM327-emulator unchanged
(default: `-n 35000 -s car`). Codes may be SAE form (`P0301`, `U0100`) or
the raw two-byte hex the emulator uses (`0301`, `C100`).

Framing: ELM327-emulator 4.0.0's built-in DTC framing omits the SAE J1979
CAN DTC-count byte and, with headers off (ATH0), prints multi-frame replies
without the ISO-TP byte-count line and `N:` frame indices -- a shape no real
ELM327 produces. By default this wrapper replaces it with J1979-conformant
framing rendered by the emulator's own positive-answer formatter, so the
output matches real hardware:

    ATH0:  010 / 0: 43 07 01 43 01 96 / 1: 02 34 02 CD 03 57 0A / 2: 24 80 01
    ATH1:  7E8 10 10 43 07 01 43 01 96 / 7E8 21 02 34 ... / 7E8 22 24 80 01

Pass --native-framing to keep the emulator's original behaviour (count-less
single frames decode fine; its multi-frame shape -- more than 3 stored codes --
does not match any real adapter and is reported as unexpectedResponse).

Requires: python3 -m pip install ELM327-emulator
"""

import argparse
import re
import sys

_SYSTEM_BITS = {"P": 0, "C": 1, "B": 2, "U": 3}
_SAE_DTC = re.compile(r"^([PCBU])([0-3])([0-9A-F]{3})$")
_RAW_DTC = re.compile(r"^[0-9A-F]{4}$")


def to_emulator_hex(code: str) -> str:
    """Encode an SAE J2012 code as two-byte hex: P0143 -> 0143, U0100 -> C100."""
    code = code.strip().upper()
    if _RAW_DTC.match(code):
        return code
    match = _SAE_DTC.match(code)
    if not match:
        raise argparse.ArgumentTypeError(
            f"invalid DTC {code!r} (expected e.g. P0301, C0035, B0001, U0100)"
        )
    system, first_digit, rest = match.groups()
    high_nibble = (_SYSTEM_BITS[system] << 2) | int(first_digit)
    return f"{high_nibble:X}{rest}"


def parse_codes(value: str) -> list:
    return [to_emulator_hex(c) for c in value.split(",") if c.strip()]


def install_conformant_dtc_framing(obd_message) -> None:
    """Make modes 03/07/0A answer `<SID+0x40> <count> <DTC bytes...>`."""

    def conformant_dtc_frames(emulator, dtc_list, sid, header=None):
        cleared = emulator.counters.get("cmd_dtc_cleared")  # set by mode 04
        codes = [] if cleared else [
            dtc.replace(" ", "").upper() for dtc in dtc_list
            if dtc and not len(dtc.replace(" ", "")) % 2
        ]
        payload = ["%02X" % len(codes)]
        payload += [code[i:i + 2] for code in codes for i in range(0, len(code), 2)]
        # PA() renders "<sid> " + payload with the emulator's ISO-TP formatter
        # (byte-count line + N: frames with ATH0, raw CAN frames with ATH1).
        return obd_message.PA(" " + " ".join(payload))

    # Scenario lambdas look `dtc_frames` up in this module at request time.
    obd_message.dtc_frames = conformant_dtc_frames


def main() -> None:
    argv = sys.argv[1:]
    if "--" in argv:
        split = argv.index("--")
        own_args, elm_args = argv[:split], argv[split + 1:]
    else:
        own_args, elm_args = argv, []

    parser = argparse.ArgumentParser(
        description="ELM327-emulator with simulated DTCs (args after -- go to the emulator)"
    )
    parser.add_argument("--stored", type=parse_codes, default=[],
                        help="comma-separated Mode 03 codes, e.g. P0301,U0100")
    parser.add_argument("--pending", type=parse_codes, default=[],
                        help="comma-separated Mode 07 codes, e.g. P0300")
    parser.add_argument("--native-framing", action="store_true",
                        help="keep ELM327-emulator's own (count-less) DTC framing")
    args = parser.parse_args(own_args)

    try:
        from elm import obd_message
        from elm.interpreter import main as elm_main
    except ImportError:
        sys.exit("ELM327-emulator is not installed: python3 -m pip install ELM327-emulator")

    # The scenario reads these module-level lists on every request.
    obd_message.DTC_STORED[:] = args.stored
    obd_message.DTC_PENDING[:] = args.pending
    if not args.native_framing:
        install_conformant_dtc_framing(obd_message)
    print(f"[meko] simulated DTCs  stored={args.stored or 'none'}  "
          f"pending={args.pending or 'none'}  framing="
          f"{'emulator-native' if args.native_framing else 'J1979 conformant'}",
          file=sys.stderr)

    sys.argv = ["elm"] + (elm_args or ["-n", "35000", "-s", "car"])
    elm_main()


if __name__ == "__main__":
    main()
