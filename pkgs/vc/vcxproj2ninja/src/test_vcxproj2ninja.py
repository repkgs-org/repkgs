import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import vcxproj2ninja as v

TOOL = Path(__file__).with_name("vcxproj2ninja.py")


class Expressions(unittest.TestCase):
    props = {"Path": "C:\\dir\\sub\\", "N": "2", "Empty": ""}  # noqa: RUF012

    def test_expand(self) -> None:
        for text, want in {
            "a$(N)c%(M)|$(None)": "a2cm|",
            "$(Path.Replace('\\', '/'))": "C:/dir/sub/",
            "$(Path.TrimEnd('\\'))": "C:\\dir\\sub",
            "$(Path.Substring(0, $(N)))|$(Path.Substring(3))": "C:|dir\\sub\\",
            "$(Path.StartsWith('C:'))|$(Path.EndsWith('x'))": "true|false",
            "$(Path.LastIndexOf('\\'))": "10",
        }.items():
            self.assertEqual(v.expand(text, self.props, {"M": "m"}), want, text)

    def test_what_it_cannot_do(self) -> None:
        for text in [
            "$([System.IO.Path]::Combine('a', 'b'))",
            "$(Path.Unknown(1))",
            "$(Path.TrimEnd('a').Trim())",
        ]:
            with self.assertRaises(v.MSBuildError):
                v.expand(text, self.props)

    def test_conditions(self) -> None:
        for text, want in {
            "$(Empty) == ''": True,
            "'$(N)|x' == '2|X' and !false": True,
            "'a' == 'b' or ('a' == 'A' And true)": True,
            "HasTrailingSlash('$(Path)')": True,
            "Exists('gone')": False,
            "'a' ==": False,
            "$([F]::X()) == 'a'": False,
        }.items():
            e = v.ET.Element("T", {"Condition": text})
            self.assertEqual(v.passes(e, self.props, "/"), want, text)


PROJECT = """<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
<PropertyGroup><ConfigurationType>DynamicLibrary</ConfigurationType><Seeded>changed</Seeded></PropertyGroup>
<ItemDefinitionGroup><ClCompile><PreprocessorDefinitions>A="$(Seeded)"</PreprocessorDefinitions></ClCompile>
</ItemDefinitionGroup>
<ItemGroup><CustomBuild Include="m.asm"><Command>ml64 /c "m.asm"</Command><Outputs>m.obj</Outputs></CustomBuild>
<ClCompile Include="..\\a b.c"/><ClCompile Include="*.cpp" Exclude="no.cpp"/></ItemGroup></Project>"""


class Command(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.src = Path(tmp.name).resolve()
        (self.src / "p").mkdir()
        (self.src / "p/x.vcxproj").write_text(PROJECT)
        for name in ["yes.cpp", "no.cpp"]:
            (self.src / "p" / name).touch()
        self.bin = self.src / "bin"
        self.bin.mkdir()
        for name in ["cc", "c++", "sed", "llvm-rc", "llvm-lib", "llvm-ml"]:
            (self.bin / name).write_text("#!/bin/sh\n")
            (self.bin / name).chmod(0o755)
        (self.bin / "sh").symlink_to("/bin/sh")

    def run_tool(
        self, *arguments: str, projects: tuple[str, ...] = ("p/x.vcxproj",)
    ) -> subprocess.CompletedProcess:
        directory = self.src.as_posix()
        options = {
            "src": directory,
            "build": directory,
            "projects": projects,
            "exclude": [],
        }
        options["properties"] = {"Seeded": "kept"}
        command = [sys.executable, TOOL, *arguments]
        return subprocess.run(
            command,
            input=json.dumps(options),
            capture_output=True,
            text=True,
            check=False,
            env=os.environ | {"PATH": str(self.bin)},
        )

    def test_ninja(self) -> None:
        self.assertEqual(
            self.run_tool("ninja").stdout,
            "p/x.vcxproj: DynamicLibrary x.dll, 3 objects\n",
        )
        ninja = (self.src / "build.ninja").read_text()
        self.assertIn("a$ b.c.obj: cc ", ninja)
        self.assertIn("yes.cpp.obj: cxx ", ninja)
        self.assertNotIn("no.cpp", ninja)
        self.assertIn('cmd = llvm-ml -m64 /c "m.asm"', ninja)
        self.assertIn("""'-DA="kept"'""", ninja)
        self.assertEqual(
            json.loads((self.src / "projects.json").read_text())[0]["name"], "x.dll"
        )

    def test_evaluate(self) -> None:
        project = json.loads(self.run_tool("evaluate", "p/x.vcxproj").stdout)
        self.assertEqual(project["props"]["Seeded"], "kept")
        self.assertEqual(project["items"][1]["path"], f"{self.src.as_posix()}/a b.c")

    def test_missing_program(self) -> None:
        (self.bin / "llvm-ml").unlink()
        self.assertIn("not on PATH: llvm-ml.", self.run_tool("ninja").stderr)

    def test_no_projects(self) -> None:
        self.assertIn(
            "vcxproj.projects is empty", self.run_tool("ninja", projects=()).stderr
        )


if __name__ == "__main__":
    unittest.main()
