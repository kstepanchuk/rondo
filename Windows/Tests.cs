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
            Assert(RadialWheel.ForFiles(new[]{"test.csv"}).Length>=3,"radial CSV has two options");
            Assert(RadialWheel.ForFiles(new[]{"a.csv","b.srt"}).Length==0,"radial mixed files are not offered incompatible conversions");
            Assert(RadialWheel.ForFiles(new[]{"a.yml"}).Length>=3,"radial .yml alias");
            Assert(RadialWheel.SectorIndex(221,80,2)==0 && RadialWheel.SectorIndex(221,360,2)==1 && RadialWheel.SectorIndex(221,221,2)==-1 && RadialWheel.SectorIndex(0,0,2)==-1,"radial clockwise hit-testing and cancel zone");
            string dir = Path.Combine(Path.GetTempPath(), "Rondo тест " + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            Assert(RadialWheel.CommandsFor(WheelMode.Convert,new[]{"sample.csv"}).Length>=3,"format-only wheel");
            Assert(RadialWheel.CommandsFor(WheelMode.Convert,new string[0]).Length==0,"no speculative formats before drag payload");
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
                string valid=Path.Combine(dir,"check.txt"); File.WriteAllText(valid,"Привет",Utf8);
                Assert(RadialWheel.CommandsFor(WheelMode.Tools,new[]{valid}).Length>=3 && RadialWheel.CommandsFor(WheelMode.Actions,new[]{valid}).Length>=3,"tools and actions offered for local file");
                Assert(RondoContext.ValidUtf8(valid),"UTF-8 tool validates Cyrillic");
                File.WriteAllBytes(valid,new byte[]{0xff,0xff}); Assert(!RondoContext.ValidUtf8(valid),"UTF-8 tool rejects invalid bytes");
                File.WriteAllText(valid,"abc",Utf8); Assert(RondoContext.Hash(valid)=="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","SHA-256 tool matches known vector");
                var textFormat=Core.AllFormats.Single(f=>f.Command=="text-utf8");
                var utf16=Path.Combine(dir,"utf16.txt");
                File.WriteAllText(utf16,"Привет 🌍",new UnicodeEncoding(false,true,true));
                var utf16Out=Core.ConvertAsync(utf16,textFormat,null).GetAwaiter().GetResult();
                Assert(File.ReadAllText(utf16Out,Utf8)=="Привет 🌍","UTF-16 conversion preserves text");
                var badUtf16=Path.Combine(dir,"bad-utf16.txt");
                File.WriteAllBytes(badUtf16,new byte[]{0xff,0xfe,0x00,0xd8});
                bool utf16Rejected=false;
                try{Core.ConvertAsync(badUtf16,textFormat,null).GetAwaiter().GetResult();}catch(IOException){utf16Rejected=true;}
                Assert(utf16Rejected&&Directory.GetFiles(dir,"bad-utf16*").Length==1,"malformed UTF-16 rejected without output");
                string watch=Path.Combine(dir,"watch");Directory.CreateDirectory(watch);
                bool available=true;
                using(var q=new WinQueueManager(Path.Combine(dir,"watch-journal"),id=>available?WinQueueManager.Find(id):null)){
                    q.AddRule(watch,textFormat);
                    available=false;
                    File.WriteAllText(Path.Combine(watch,"waiting.txt"),"queued",Utf8);
                    File.WriteAllBytes(Path.Combine(watch,"unrelated.png"),new byte[]{1,2,3});
                    q.Scan();System.Threading.Thread.Sleep(2100);q.Scan();
                    Assert(q.Ledger.Snapshot().Jobs.Count==0,"watch pauses while engine unavailable");
                    available=true;q.Scan();System.Threading.Thread.Sleep(2100);q.Scan();
                    Assert(q.Ledger.Snapshot().Jobs.Count==1,"watch resumes only matching extension");
                    var resumed=q.Step().GetAwaiter().GetResult();
                    Assert(resumed.Phase==WinJobPhase.Succeeded&&File.ReadAllText(resumed.Output,Utf8)=="queued","resumed watch publishes correct output");
                }
                string zip=Path.Combine(dir,"normal.zip");
                using(var z=new System.IO.Compression.ZipArchive(new FileStream(zip,FileMode.CreateNew),System.IO.Compression.ZipArchiveMode.Create)){
                    using(var w=new StreamWriter(z.CreateEntry("hello.txt").Open(),Utf8))w.Write("ordinary archive");
                }
                var unpack=Core.AllFormats.Single(f=>f.Command=="unpack");
                var extracted=Core.ConvertAsync(zip,unpack,dir).GetAwaiter().GetResult();
                Assert(File.ReadAllText(Path.Combine(extracted,"hello.txt"),Utf8)=="ordinary archive","ordinary ZIP preserved");
                string bad=Path.Combine(dir,"wrong.json");
                File.WriteAllText(bad,"not-json",Utf8);
                bool rejected=false;
                try { Core.ConvertAsync(bad,Core.Formats[3],null).GetAwaiter().GetResult(); } catch(IOException) { rejected=true; }
                Assert(rejected && !File.Exists(Path.Combine(dir,"wrong.csv")) && Directory.GetFiles(dir,".rondo-*.tmp").Length==0,"invalid JSON rejected, no partial output");
            } finally { Directory.Delete(dir,true); }
        }
    }
}
