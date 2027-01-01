using System;
using System.IO;
using System.Text;
using System.Linq;

namespace Rondo.Windows
{
    static class Tests
    {
        static void Assert(bool ok, string description)
        { if (!ok) throw new Exception("FAIL: " + description); Console.WriteLine("PASS: " + description); }
        static readonly Encoding Utf8 = new UTF8Encoding(false,true);
        static void Main(string[] args)
        {
            Assert(RadialWheel.ForFiles(new[]{"test.csv"}).Length==2,"radial CSV has two options");
            Assert(RadialWheel.ForFiles(new[]{"a.csv","b.srt"}).Length==0,"radial mixed files are not offered incompatible conversions");
            Assert(RadialWheel.ForFiles(new[]{"a.yml"}).Length==2,"radial .yml alias");
            Assert(RadialWheel.SectorIndex(310,190,2)==0 && RadialWheel.SectorIndex(70,190,2)==1 && RadialWheel.SectorIndex(190,190,2)==-1 && RadialWheel.SectorIndex(190,400,2)==-1,"radial clockwise hit-testing and cancel zone");
            string dir = Path.Combine(Path.GetTempPath(), "Rondo тест " + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            try {
                string[] inputs = {
                    "1\r\n00:00:01,000 --> 00:00:02,500\r\nПривет\r\n\r\n",
                    "WEBVTT\n\n00:00:01.000 --> 00:00:02.500\nПривет\n\n",
                    "name,city\nАнна,Курган\n",
                    "[{\"name\":\"Анна\",\"city\":\"Курган\"}]\n",
                    "- name: Анна\n  city: Курган\n",
                    "[{\"name\":\"Анна\",\"city\":\"Курган\"}]\n",
                    "name,city\nАнна,Курган\n",
                    "- name: Анна\n  city: Курган\n"
                };
                for(int i=0;i<Core.Formats.Length;i++){
                    var format=Core.Formats[i];
                    string path=Path.Combine(dir,"файл " + i + "." + format.Source);
                    File.WriteAllText(path, inputs[i], Utf8);
                    byte[] original=File.ReadAllBytes(path);
                    string target=Path.Combine(dir,Path.GetFileNameWithoutExtension(path)+"."+format.Target);
                    File.WriteAllText(target,"DO NOT OVERWRITE",Utf8);
                    string result=Core.ConvertAsync(path,format,null).GetAwaiter().GetResult();
                    var actual=File.ReadAllText(result,Utf8);
                    Assert(actual.Contains(i<2?"Привет":"Анна") && actual.Contains(i<2?"00:00:01":"Курган"),format.Command + " UTF-8 output");
                    Assert(File.ReadAllText(target,Utf8)=="DO NOT OVERWRITE" && result != target && File.ReadAllBytes(path).SequenceEqual(original),format.Command+" preserves original and existing output");
                    if(i==0) Assert(actual.StartsWith("WEBVTT") && actual.Contains("00:00:01.000 --> 00:00:02.500"),"valid WebVTT timestamps");
                    if(i==1) Assert(actual.StartsWith("1\n") && actual.Contains("00:00:01,000 --> 00:00:02,500"),"valid SubRip timestamps");
                    if(i==2 || i==4) Assert(actual.TrimStart().StartsWith("[") && actual.Contains("\"name\""),"JSON array output");
                    if(i==3 || i==7) Assert(actual.StartsWith("name,city") || actual.StartsWith("city,name"),"CSV header output");
                    if(i==5 || i==6) Assert(actual.Contains("name:") && actual.Contains("city:"),"YAML mapping output");
                }
                string bad=Path.Combine(dir,"wrong.json");
                File.WriteAllText(bad,"not-json",Utf8);
                bool rejected=false;
                try { Core.ConvertAsync(bad,Core.Formats[3],null).GetAwaiter().GetResult(); } catch(IOException) { rejected=true; }
                Assert(rejected && !File.Exists(Path.Combine(dir,"wrong.csv")) && Directory.GetFiles(dir,".rondo-*.tmp").Length==0,"invalid JSON rejected, no partial output");
            } finally { Directory.Delete(dir,true); }
        }
    }
}
