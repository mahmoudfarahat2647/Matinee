import io
import struct
import unittest

import webview_devtools


class FrameTest(unittest.TestCase):
    def test_reads_back_every_size(self):
        for size in (0, 125, 126, 65535, 65536):
            with self.subTest(size=size):
                payload = b"x" * size
                frame = webview_devtools.encode_frame(payload)
                # A server sends the same frame without a mask.
                head = 2 + (0 if size < 126 else 2 if size < 1 << 16 else 8)
                unmasked = (
                    bytes([frame[0], frame[1] & 0x7F])
                    + frame[2:head]
                    + frame[head + 4 :]
                )
                self.assertEqual(
                    webview_devtools.read_message(io.BytesIO(unmasked).read), payload
                )

    def test_joins_parts_and_skips_a_ping_between_them(self):
        parts = b"\x01\x02ab" + b"\x89\x00" + b"\x80\x01c"
        self.assertEqual(
            webview_devtools.read_message(io.BytesIO(parts).read), b"abc"
        )

    def test_reports_a_closed_connection(self):
        with self.assertRaises(ConnectionError):
            webview_devtools.read_message(
                io.BytesIO(struct.pack("!BB", 0x88, 0)).read
            )


if __name__ == "__main__":
    unittest.main()
