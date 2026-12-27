"""Run Windows inventory collection and record its history."""

import argparse
import json
import logging
import os
import sys
from pathlib import Path

from collectors import collect, powershell
from history import error_summary, record_run


def notify(title: str) -> None:
    powershell(
        "$xml = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, "
        "ContentType = WindowsRuntime]::new(); "
        f"$xml.LoadXml('<toast><visual><binding template=\"ToastGeneric\"><text>{title}</text>"
        "</binding></visual></toast>'); "
        r"$app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'; "
        "$manager = [Windows.UI.Notifications.ToastNotificationManager, "
        "Windows.UI.Notifications, ContentType = WindowsRuntime]; "
        "$manager::CreateToastNotifier($app).Show("
        "[Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, "
        "ContentType = WindowsRuntime]::new($xml))",
        timeout=15,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, help="Path to the SQLite history database")
    notifications = parser.add_mutually_exclusive_group()
    notifications.add_argument("--toast", action="store_true", help="Show a Windows notification when tracking finishes")
    notifications.add_argument("--no-toast", dest="toast", action="store_false", help="Suppress notifications (default)")
    parser.set_defaults(toast=False)
    args = parser.parse_args()
    data_directory = Path(os.environ["LOCALAPPDATA"]) / "Windows Tracker"
    database = args.db or data_directory / "history.sqlite3"
    log = args.db.with_suffix(".log") if args.db else data_directory / "track.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    logging.basicConfig(filename=log, encoding="utf-8", level=logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    logging.info("Starting SQLite collection")
    try:
        settings_path = Path(__file__).with_name("tracked-files.json")
        tracked_files = None
        if settings_path.exists():
            tracked_files = json.loads(settings_path.read_text(encoding="utf-8-sig"))["TrackedFiles"]
        run_id, status = record_run(database, collect(tracked_files))
        logging.info("SQLite run %s finished with status %s", run_id, status)
        print(f"Run {run_id}: {status}. Database: {database}")
    except Exception as error:
        status = "failed"
        logging.error("SQLite tracking failed: %s", error_summary(error))
        print(f"Tracking failed. See {log}.", file=sys.stderr)
    if args.toast:
        title = {
            "success": "Tracking complete",
            "partial": "Tracking completed with errors",
            "failed": "Tracking failed",
        }[status]
        try:
            notify(title)
        except Exception as error:
            logging.warning("Could not show notification: %s", error_summary(error))
    return 0 if status == "success" else 1


if __name__ == "__main__":
    raise SystemExit(main())
