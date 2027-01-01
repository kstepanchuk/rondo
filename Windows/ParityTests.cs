using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.IO.Compression;
using System.Drawing;
using System.Drawing.Imaging;
using System.Collections.Generic;

namespace Rondo.Windows
{
    internal static class ParityTests
    {
        static readonly HashSet<string> Passed=new HashSet<string>();
        static void Check(bool condition,string label){if(!condition)throw new Exception("FAIL: "+label);Console.WriteLine("PASS: "+label);}
        static string Exec(string exe,params string[] args){return Engines.Run(exe,args,120).GetAwaiter().GetResult();}
        static string Convert(string dir,string input,string id)
        {
            var op=Core.AllFormats.Single(f=>f.Command==id);
            Check(Core.Matches(input,op),id+" offered");
            byte[] source=File.ReadAllBytes(input);
            string output=Core.ConvertAsync(input,op,dir).GetAwaiter().GetResult();
            Check((File.Exists(output)&&new FileInfo(output).Length>0)||(Directory.Exists(output)&&Directory.GetFiles(output,"*",SearchOption.AllDirectories).Length>0),id+" nonempty output");
            Check(File.ReadAllBytes(input).SequenceEqual(source),id+" source unchanged");
            Passed.Add(id);
            return output;
        }
        static string MakeOfficeFixture(string dir,string input,string filter){
            string output=Path.Combine(dir,"fixture-"+Guid.NewGuid().ToString("N"));
            string profile=Path.Combine(Path.GetTempPath(),"RQA-"+Guid.NewGuid().ToString("N").Substring(0,8));
            Directory.CreateDirectory(output);Directory.CreateDirectory(profile);
            try { Exec(Engines.Office,"-env:UserInstallation="+new Uri(profile+Path.DirectorySeparatorChar).AbsoluteUri,"--headless","--convert-to",filter,"--outdir",output,input); }
            finally { for(int i=0;i<8;i++){try{if(Directory.Exists(profile))Directory.Delete(profile,true);break;}catch(IOException){System.Threading.Thread.Sleep(200);}catch(UnauthorizedAccessException){System.Threading.Thread.Sleep(200);}} }
            return Directory.GetFiles(output).Single();
        }
        static void Main(string[] args)
        {
            string dir=Path.Combine(Path.GetTempPath(),"Rondo parity "+Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            try{
                Console.OutputEncoding=Encoding.UTF8;
                string video=Path.Combine(dir,"Видеотест.mp4"), audio=Path.Combine(dir,"Звук.wav"), image=Path.Combine(dir,"Картинка.png");
                Exec(Engines.Ffmpeg,"-hide_banner","-loglevel","error","-nostdin","-f","lavfi","-i","testsrc2=size=128x96:rate=10","-f","lavfi","-i","sine=frequency=1000:sample_rate=48000","-t","0.8","-c:v","libx264","-pix_fmt","yuv420p","-c:a","aac",video);
                Exec(Engines.Ffmpeg,"-hide_banner","-loglevel","error","-nostdin","-f","lavfi","-i","sine=frequency=1000:sample_rate=48000","-t","0.8","-c:a","pcm_s16le",audio);
                using(var b=new Bitmap(100,80)){using(var g=Graphics.FromImage(b)){g.Clear(Color.Blue);g.FillRectangle(Brushes.Red,0,0,25,40);}b.Save(image,ImageFormat.Png);}
                // A compatible actual file, but no implicit same-extension conversion.
                var cv=RadialWheel.CommandsFor(WheelMode.Convert,new[]{video});
                var ct=RadialWheel.CommandsFor(WheelMode.Tools,new[]{video});
                Check(cv.Length>=8&&ct.Length>=8,"video wheel catalog expands");
                var page=RadialWheel.PageOf(cv,0);Check(page.Length<=8,"page max eight");
                if(cv.Length>8)Check(page.Last().Id=="__more" && RadialWheel.PageOf(cv,1).First().Id==cv[7].Id,"paging to more operations");
                var errs=new List<string>();
                Action<string,string[]> all=(input,ids)=>{
                    foreach(string id in ids){
                        try{string o=Convert(dir,input,id);Check(new FileInfo(input).Length>0,"source survives "+id);}
                        catch(Exception ex){errs.Add(id+": "+ex.Message);Console.WriteLine("FAILED: "+id+" "+ex.Message);}
                    }
                };
                all(video,new[]{"ff-mov","ff-webm","ff-video-gif","ff-mp3","ff-wav","ff-m4a","ff-flac","ff-ogg","ff-hap","ff-hap_alpha","ff-hap_q","v-720","v-rot","v-small","v-vertical","v-fast","v-frame","v-remux","v-mute"});
                all(audio,new[]{"ff-mp3","ff-m4a","ff-flac","ff-ogg","a-normal","a-mono","a-speed","a-48k"});
                all(image,new[]{"img-jpg","img-tiff","img-gif","img-bmp","img-webp","img-avif","img-half","img-rot","img-flip","square","web","img-exif","img-pdf"});
                string jpg=Directory.GetFiles(dir,"Картинка*.jpg").First();
                all(jpg,new[]{"img-png"});
                string subs=Path.Combine(dir,"Субтитры.srt");
                File.WriteAllText(subs,"1\r\n00:00:00,000 --> 00:00:00,700\r\nПривет Rondo\r\n\r\n",new UTF8Encoding(false));
                string subVideo=Path.Combine(dir,"Субтитры.mkv");
                Exec(Engines.Ffmpeg,"-hide_banner","-loglevel","error","-nostdin","-i",video,"-i",subs,"-map","0:v","-map","0:a","-map","1:s","-c","copy",subVideo);
                Check(File.ReadAllText(Convert(dir,subVideo,"v-subs")).Contains("Привет Rondo"),"embedded subtitles extracted");
                string pdf=Directory.GetFiles(dir,"Картинка*.pdf").First();
                all(pdf,new[]{"pdf-png","pdf-rot","pdf-small","pdf-explode","pdf-split"});
                var text=Path.Combine(dir,"Текст.md");File.WriteAllText(text,"# Проверка\n\nТекст Rondo.\n",new UTF8Encoding(false));
                all(text,new[]{"pandoc-docx","pandoc-rtf","pandoc-txt","pandoc-html","pandoc-odt","pandoc-epub","zip","7z"});
                string html=Directory.GetFiles(dir,"Текст*.html").First();
                Check(File.ReadAllText(Convert(dir,html,"pandoc-md")).Contains("Rondo"),"HTML -> Markdown");
                string legacy=Path.Combine(dir,"legacy.txt");
                File.WriteAllText(legacy,"Привет Rondo",Encoding.Unicode);
                Check(File.ReadAllText(Convert(dir,legacy,"text-utf8"),new UTF8Encoding(false,true)).Contains("Привет"),"UTF-16LE BOM -> UTF-8");
                string seven=Directory.GetFiles(dir,"Текст*.7z").First();string sevenOut=Convert(dir,seven,"unpack-7z");Check(File.ReadAllText(Path.Combine(sevenOut,"Текст.md")).Contains("Rondo"),"7z roundtrip");
                string archive=Directory.GetFiles(dir,"Текст*.zip").First();
                string extracted=Convert(dir,archive,"unpack");Check(File.ReadAllText(Path.Combine(extracted,"Текст.md")).Contains("Rondo"),"ZIP roundtrip");
                string bad=Path.Combine(dir,"bad.zip");
                using(var fs=File.Create(bad))using(var z=new ZipArchive(fs,ZipArchiveMode.Create)){var e=z.CreateEntry("../escape.txt");using(var w=new StreamWriter(e.Open()))w.Write("never");}
                bool rejected=false;try{Convert(dir,bad,"unpack");}catch(IOException){rejected=true;}Check(rejected&&!File.Exists(Path.Combine(dir,"escape.txt")),"ZIP traversal refused");
                string existing=Path.Combine(dir,"Картинка.jpg");byte[] old=File.ReadAllBytes(existing);
                string rerun=Convert(dir,image,"img-jpg");Check(rerun!=existing&&File.ReadAllBytes(existing).SequenceEqual(old),"unique destination untouched");
                Check(Directory.GetDirectories(dir,".rondo-*").Length==0,"no temporary folders left");
                                string table=Path.Combine(dir,"Таблица.csv");
                File.WriteAllText(table,"name,city\nАнна,Курган\n\"quoted,name\",\"quoted\"\"value\"\n",new UTF8Encoding(false));
                string xlsx=Convert(dir,table,"csv-xlsx");
                string csv=Convert(dir,xlsx,"xlsx-csv");
                Check(File.ReadAllText(csv).Contains("Анна,Курган")&&File.ReadAllText(csv).Contains("\"quoted,name\""),"XLSX first sheet roundtrip");
                string json=Convert(dir,xlsx,"xlsx-json");Check(File.ReadAllText(json).Contains("Анна"),"XLSX JSON roundtrip");
                string yml=Convert(dir,xlsx,"xlsx-yaml");Check(File.ReadAllText(yml).Contains("Курган"),"XLSX YAML roundtrip");
                string xlsx2=Convert(dir,json,"data-xlsx");Check(File.Exists(xlsx2),"JSON XLSX");
                foreach(var batch in new[]{new[]{"batch-zip",text,audio},new[]{"batch-pdf",pdf,image},new[]{"batch-collage",image,existing},new[]{"batch-image-video",image,audio}}){
                    string output=BatchTools.Execute(batch.Skip(1).ToArray(),batch[0]).GetAwaiter().GetResult();
                    Check(File.Exists(output),batch[0]+" actual output");
                }
                // Synthetic HDR PQ frames; no source media downloaded.
                string hdr=Path.Combine(dir,"HDR.mkv");
                Exec(Engines.Ffmpeg,"-hide_banner","-loglevel","error","-nostdin","-f","lavfi","-i","testsrc2=size=128x96:rate=5","-t","0.4","-c:v","libx265","-pix_fmt","yuv420p10le","-x265-params","colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc",hdr);
                string sdr=Convert(dir,hdr,"hdr-sdr");
                string tags=Exec(Engines.Ffprobe,"-v","error","-select_streams","v:0","-show_entries","stream=color_transfer,color_space,color_primaries","-of","csv=p=0",sdr);
                Check(tags.Split(',').Count(t=>t.Trim()=="bt709")==3,"HDR to SDR bt709 output signaling");
                string raw=Path.Combine(dir,"raw.h264");Exec(Engines.Ffmpeg,"-hide_banner","-loglevel","error","-nostdin","-i",video,"-an","-c:v","copy","-bsf:v","h264_mp4toannexb","-f","h264",raw);
                string mp4=Convert(dir,raw,"ff-mp4");Check(File.Exists(mp4),"raw H264 converted");
                string rawHevc=Path.Combine(dir,"raw.h265");Exec(Engines.Ffmpeg,"-hide_banner","-loglevel","error","-nostdin","-i",video,"-an","-c:v","libx265","-f","hevc",rawHevc);
                string mp42=Convert(dir,rawHevc,"ff-mp4");Check(File.Exists(mp42),"raw HEVC converted");
                                if(Engines.Office!=null){
                    string doc=Directory.GetFiles(dir,"Текст*.docx").First();
                    string officePdf=Convert(dir,doc,"office-pdf");
                    Check(new FileInfo(officePdf).Length>1000,"LibreOffice DOCX to PDF");
                    string docLegacy=MakeOfficeFixture(dir,doc,"doc:MS Word 97");
                    foreach(var id in new[]{"office-docx","office-rtf","office-txt","office-odt"})all(docLegacy,new[]{id});
                    string xls=MakeOfficeFixture(dir,xlsx,"xls:MS Excel 97");
                    all(xls,new[]{"office-xlsx","office-csv"});
                    string slides=Path.Combine(dir,"slides.pptx");
                    Exec(Engines.Pandoc,"--sandbox","--from","markdown","--to","pptx",text,"-o",slides);
                    string slidesOut=Convert(dir,slides,"slides-png");
                    Check(Directory.GetFiles(slidesOut,"*.png").Length>0,"slides rasterized");
                    Check(File.ReadAllText(Convert(dir,officePdf,"pdf-txt")).Contains("Rondo"),"PDF text extracted");
                    string dataPdf=Convert(dir,xlsx,"office-pdf");
                    Check(new FileInfo(dataPdf).Length>1000,"LibreOffice XLSX to PDF");
                    string markPdf=Convert(dir,text,"md-pdf");
                    Check(new FileInfo(markPdf).Length>1000,"Markdown to PDF");
                }
                // Blood transformations have their own semantic fixture tests in Tests.cs.
                // Invoke each here as well, so coverage is checked against the actual enabled catalog.
                string[] bloodInputs={subs,Path.Combine(dir,"test.vtt"),table,json,yml,json,table,yml};
                File.WriteAllText(bloodInputs[1],"WEBVTT\n\n00:00:00.000 --> 00:00:00.700\nПривет Rondo\n\n",new UTF8Encoding(false));
                for(int i=0;i<Core.Formats.Length;i++)all(bloodInputs[i],new[]{Core.Formats[i].Command});
                var untested=Core.AllFormats.Select(f=>f.Command).Except(Passed).ToArray();
                Console.WriteLine("PASSED CATALOG: "+Passed.Count+"/"+Core.AllFormats.Length);
                if(untested.Length>0)errs.Add("Unverified catalog operations: "+String.Join(", ",untested));
                if(errs.Count>0)throw new Exception(String.Join("\n",errs));
            } finally {Directory.Delete(dir,true);}
        }
    }
}
