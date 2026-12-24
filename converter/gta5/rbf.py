"""RBF ("RBF0"): RAGE's binary XML, used by a few ``.ymt`` files such as
``gtxd.ymt`` (the parent texture-dictionary map, ``CMapParentTxds``).

Stream after the 4-byte magic ``RBF0`` (layout from CodeWalker's public
``RbfFile.cs``, reimplemented):

* ``FF FF``                      close the current element
* ``FD FF`` i32 n, n bytes        text/bytes content of the current element
* ``idx type``                    an element or attribute; when ``idx`` equals
  the number of names seen so far it is followed by ``u16 len, name`` (a new
  name). ``type``: 0x00 element (followed by 6 bytes, then children),
  0x10 u32, 0x20 true, 0x30 false, 0x40 f32, 0x50 3 x f32, 0x60 u16 len +
  string.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field

RBF_MAGIC = b"RBF0"


class RbfError(Exception):
    pass


@dataclass
class RbfNode:
    name: str
    children: list = field(default_factory=list)  # RbfNode | (name, value) | bytes
    attrs: dict = field(default_factory=dict)

    @property
    def text(self) -> str:
        for c in self.children:
            if isinstance(c, (bytes, bytearray)):
                return c.split(b"\0", 1)[0].decode("latin-1")
        return ""

    def find(self, name: str) -> "RbfNode | None":
        for c in self.children:
            if isinstance(c, RbfNode) and c.name == name:
                return c
        return None

    def findall(self, name: str) -> list["RbfNode"]:
        return [c for c in self.children if isinstance(c, RbfNode) and c.name == name]


def is_rbf(data: bytes) -> bool:
    return data[:4] == RBF_MAGIC


def parse_rbf(data: bytes) -> RbfNode:
    if not is_rbf(data):
        raise RbfError("not an RBF0 file")
    pos = 4
    names: list[str] = []
    stack: list[RbfNode | None] = []
    cur: RbfNode | None = None
    root: RbfNode | None = None
    n = len(data)
    while pos < n:
        idx = data[pos]
        pos += 1
        if idx == 0xFF:
            if data[pos] != 0xFF:
                raise RbfError(f"bad close tag at {pos}")
            pos += 1
            if not stack:
                raise RbfError("unbalanced close tag")
            cur = stack.pop()
            if cur is None:
                break
            continue
        if idx == 0xFD:
            if data[pos] != 0xFF:
                raise RbfError(f"bad content tag at {pos}")
            (ln,) = struct.unpack_from("<i", data, pos + 1)
            pos += 5
            if cur is None:
                raise RbfError("content outside an element")
            cur.children.append(data[pos : pos + ln])
            pos += ln
            continue
        typ = data[pos]
        pos += 1
        if idx == len(names):
            (ln,) = struct.unpack_from("<H", data, pos)
            names.append(data[pos + 2 : pos + 2 + ln].decode("latin-1"))
            pos += 2 + ln
        elif idx > len(names):
            raise RbfError(f"name index {idx} out of range at {pos}")
        name = names[idx]
        if typ == 0x00:
            pos += 6
            node = RbfNode(name)
            if cur is None:
                if root is not None:
                    raise RbfError("second root element")
                root = node
            else:
                cur.children.append(node)
            stack.append(cur)
            cur = node
            continue
        if cur is None:
            raise RbfError("value outside an element")
        if typ == 0x10:
            (v,) = struct.unpack_from("<I", data, pos)
            pos += 4
        elif typ == 0x20:
            v = True
        elif typ == 0x30:
            v = False
        elif typ == 0x40:
            (v,) = struct.unpack_from("<f", data, pos)
            pos += 4
        elif typ == 0x50:
            v = struct.unpack_from("<3f", data, pos)
            pos += 12
        elif typ == 0x60:
            (ln,) = struct.unpack_from("<H", data, pos)
            v = data[pos + 2 : pos + 2 + ln].decode("latin-1")
            pos += 2 + ln
        else:
            raise RbfError(f"unknown RBF value type 0x{typ:02X} at {pos}")
        cur.attrs[name] = v
    if root is None:
        raise RbfError("empty RBF")
    return root


def parent_txds(root: RbfNode) -> list[tuple[str, str]]:
    """``CMapParentTxds`` -> [(parent, child)]."""
    rel = root.find("txdRelationships")
    if rel is None:
        return []
    out = []
    for it in rel.findall("item") + rel.findall("Item"):
        p, c = it.find("parent"), it.find("child")
        if p is not None and c is not None and p.text and c.text:
            out.append((p.text, c.text))
    return out
