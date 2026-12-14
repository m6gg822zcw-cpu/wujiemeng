import asyncio
import unittest
from unittest.mock import patch

import relay


class RelayTests(unittest.IsolatedAsyncioTestCase):
    def test_egress(self):
        for text in ("0.0.0.0", "127.0.0.1", "192.168.1.1", "10.1.2.3", "172.16.0.9",
                     "169.254.169.254", "169.254.0.4", "100.100.100.200", "224.0.0.2",
                     "168.63.129.16", "192.0.0.9", "192.88.99.9", "::1", "ff02::1",
                     "fd00::5", "fe80::a", "::ffff:127.0.0.1", "64:ff9b::a00:1", "2002:7f00:1::"):
            self.assertFalse(relay.public_ip(text), text)
        self.assertTrue(relay.public_ip("1.1.1.1"))
        self.assertTrue(relay.public_ip("2606:4700:4700::1111"))
        for authority in ("localhost", "127.0.0.1", "[::1]", "a..example", "h.invalid", "x.y@a.test"):
            with self.assertRaises(ValueError):
                relay.parse_host(f"CONNECT {authority}:443 HTTP/1.1".encode())
        self.assertEqual(relay.parse_host(b"CONNECT novelai.quicktagcloud.com:443 HTTP/1.1"), "novelai.quicktagcloud.com")

    async def test_mixed_dns_is_rejected(self):
        loop = asyncio.get_running_loop()
        with patch.object(loop, "getaddrinfo", return_value=[
            (2, 1, 6, "", ("1.1.1.1",443)), (2, 1, 6, "", ("127.0.0.1",443))
        ]), patch("asyncio.open_connection") as dial:
            with self.assertRaises(ValueError):
                await relay.connect("example.org")
            dial.assert_not_called()

    async def test_bidirectional_and_scope(self):
        async def echo(reader, writer):
            try:
                writer.write(await reader.readexactly(65536))
                await writer.drain()
            finally:
                writer.close()

        server = await asyncio.start_server(relay.accept, "127.0.0.1", 0, limit=8192)
        dest = await asyncio.start_server(echo, "127.0.0.1", 0)
        real_connect = asyncio.open_connection

        async def dial(address, port):
            self.assertEqual((address,port), ("1.1.1.1",443))
            return await real_connect(*dest.sockets[0].getsockname())

        async with server, dest:
            addr = server.sockets[0].getsockname()
            for request in ["CONNECT test.invalid:443 HTTP/1.1", "CONNECT x.test:80 HTTP/1.1", "GET / HTTP/1.1"]:
                reader, writer = await real_connect(*addr)
                writer.write((request+"\r\n\r\n").encode())
                await writer.drain()
                self.assertIn(b"403 Forbidden",await asyncio.wait_for(reader.read(),3))
                writer.close()
                await writer.wait_closed()
            reader, writer = await real_connect(*addr)
            with patch.object(asyncio.get_running_loop(),"getaddrinfo",return_value=[(2,1,6,"",("1.1.1.1",443))]), \
                    patch("asyncio.open_connection",side_effect=dial):
                writer.write(b"CONNECT art.example.org:443 HTTP/1.1\r\n\r\n")
                await writer.drain()
                self.assertIn(b"200 Connection Established", await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"),3))
                block = bytes(range(256))*256
                writer.write(block)
                await writer.drain()
                self.assertEqual(await asyncio.wait_for(reader.readexactly(len(block)),3),block)
            writer.close()
            await writer.wait_closed()


if __name__ == "__main__":
    unittest.main()
