"""Remove PIN traces in the pinned Minimuxer checkout before compiling Violet."""
from pathlib import Path

root = Path(__file__).resolve().parents[2] / "Dependencies" / "minimuxer"
for file, traces in {
    "Sources/Services/WirelessPairService.swift": ["gateway onPin callback (pin="],
    "DeviceGateway/idevice/IdeviceGateway.swift": [
        "startWirelessPair() received pin:", "pin_callback received user entered PIN:"
    ],
}.items():
    path = root / file
    lines = path.read_text().splitlines(keepends=True)
    filtered = [line for line in lines if not any(token in line for token in traces)]
    if filtered != lines:
        path.write_text("".join(filtered))
