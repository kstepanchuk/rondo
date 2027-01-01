using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Globalization;
using System.Text;
using System.Linq;
using System.Xml;
using System.Xml.Linq;
using System.Threading.Tasks;

namespace Rondo.Windows
{
    internal static class Tables
    {
        static readonly XNamespace X="http://schemas.openxmlformats.org/spreadsheetml/2006/main";
        static readonly XNamespace Rel="http://schemas.openxmlformats.org/officeDocument/2006/relationships";
        static readonly XNamespace Pkg="http://schemas.openxmlformats.org/package/2006/relationships";
        static readonly Encoding Utf8=new UTF8Encoding(false,true);
        const int MaxRows=100000,MaxCols=1024,MaxCells=1000000;
        internal static Conversion[] Operations()
        {
            var ops=new[]{
                new Conversion("CSV","xlsx","csv-xlsx","XLSX","csv",(s,d)=>Task.Run(()=>CsvXlsx(s,d)),WheelMode.Convert,"","Таблица"),
                new Conversion("XLSX","csv","xlsx-csv","CSV","xlsx",(s,d)=>Task.Run(()=>XlsxCsv(s,d)),WheelMode.Convert,"","Первый лист"),
                new Conversion("DATA","xlsx","data-xlsx","XLSX","json yaml yml",DataXlsx,WheelMode.Convert,"","Таблица"),
                new Conversion("XLSX","json","xlsx-json","JSON","xlsx",(s,d)=>XlsxData(s,d,"json"),WheelMode.Convert,"","Первый лист"),
                new Conversion("XLSX","yaml","xlsx-yaml","YAML","xlsx",(s,d)=>XlsxData(s,d,"yaml"),WheelMode.Convert,"","Первый лист")
            };
            return Core.BloodAvailable?ops:ops.Take(2).ToArray();
        }
        static async Task DataXlsx(string s,string d)
        {
            var ext=Path.GetExtension(s).TrimStart('.').ToLowerInvariant();
            if(ext=="yml")ext="yaml";
            var fmt=Core.Formats.Single(x=>x.Source==ext&&x.Target=="csv");
            var converted=await Core.ConvertAsync(s,fmt,Path.GetDirectoryName(d)).ConfigureAwait(false);
            CsvXlsx(converted,d);
        }
        static async Task XlsxData(string s,string d,string ext)
        {
            var csv=Path.Combine(Path.GetDirectoryName(d),"intermediate.csv");XlsxCsv(s,csv);
            var fmt=Core.Formats.Single(x=>x.Source=="csv"&&x.Target==ext);
            var converted=await Core.ConvertAsync(csv,fmt,Path.GetDirectoryName(d)).ConfigureAwait(false);
            File.Move(converted,d);
        }
        internal static List<string[]> ReadCsv(string s)
        {
            if(new FileInfo(s).Length>32L*1024*1024)throw new IOException("CSV более 32 МБ.");
            string text=File.ReadAllText(s,Utf8);
            var rows=new List<string[]>(); var row=new List<string>();var b=new StringBuilder();bool quoted=false,afterQuote=false;
            int cells=0;
            // Delimiter based on first non-quoted line, allowing common European exports.
            int comma=0,semi=0;bool q=false;
            foreach(char x in text){if(x=='"')q=!q;else if(!q&&(x=='\r'||x=='\n'))break;else if(!q&&x==',')comma++;else if(!q&&x==';')semi++;}
            char sep=semi>comma?';':',';
            Action cell=()=>{if(row.Count>=MaxCols||++cells>MaxCells)throw new IOException("Слишком большая таблица.");row.Add(b.ToString());b.Clear();afterQuote=false;};
            Action finish=()=>{cell();if(rows.Count>=MaxRows)throw new IOException("Слишком много строк.");rows.Add(row.ToArray());row.Clear();};
            for(int i=0;i<text.Length;i++){
                char ch=text[i];
                if(quoted){
                    if(ch=='"'){if(i+1<text.Length&&text[i+1]=='"'){b.Append('"');i++;}else{quoted=false;afterQuote=true;}}
                    else b.Append(ch);
                }else if(ch==sep)cell();
                else if(ch=='\r'||ch=='\n'){if(ch=='\r'&&i+1<text.Length&&text[i+1]=='\n')i++;finish();}
                else if(ch=='"'&&b.Length==0&&!afterQuote)quoted=true;
                else if(afterQuote||ch=='"')throw new IOException("Некорректный CSV: кавычки.");
                else b.Append(ch);
            }
            if(quoted)throw new IOException("Незакрытые кавычки в CSV.");
            if(row.Count>0||b.Length>0||afterQuote)finish();
            return rows;
        }
        static string Col(int i)
        {
            string r="";i++;
            while(i>0){i--;r=(char)('A'+i%26)+r;i/=26;}
            return r;
        }
        static int ColIndex(string address)
        {
            int c=0;foreach(char x in address){if(x<'A'||x>'Z')break;c=checked(c*26+x-'A'+1);if(c>MaxCols)throw new IOException("Слишком много столбцов.");}
            if(c==0)throw new IOException("Некорректный адрес ячейки.");
            return c-1;
        }
        static void Entry(ZipArchive z,string name,string xml)
        {
            var e=z.CreateEntry(name,CompressionLevel.Optimal);using(var w=new StreamWriter(e.Open(),Utf8))w.Write(xml);
        }
        static void CsvXlsx(string src,string output)
        {
            var rows=ReadCsv(src);
            using(var f=new FileStream(output,FileMode.CreateNew,FileAccess.Write))
            using(var z=new ZipArchive(f,ZipArchiveMode.Create,false)){
                Entry(z,"[Content_Types].xml","<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>");
                Entry(z,"_rels/.rels","<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>");
                Entry(z,"xl/workbook.xml","<workbook xmlns=\""+X+"\" xmlns:r=\""+Rel+"\"><sheets><sheet name=\"Sheet1\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>");
                Entry(z,"xl/_rels/workbook.xml.rels","<Relationships xmlns=\""+Pkg+"\"><Relationship Id=\"rId1\" Type=\""+Rel+"/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>");
                var sheet=z.CreateEntry("xl/worksheets/sheet1.xml",CompressionLevel.Optimal);
                using(var writer=XmlWriter.Create(sheet.Open(),new XmlWriterSettings{Encoding=Utf8,CloseOutput=true})){
                    writer.WriteStartElement("worksheet",X.NamespaceName);writer.WriteStartElement("sheetData",X.NamespaceName);
                    for(int i=0;i<rows.Count;i++){
                        writer.WriteStartElement("row",X.NamespaceName);writer.WriteAttributeString("r",(i+1).ToString(CultureInfo.InvariantCulture));
                        for(int j=0;j<rows[i].Length;j++){
                            writer.WriteStartElement("c",X.NamespaceName);writer.WriteAttributeString("r",Col(j)+(i+1));writer.WriteAttributeString("t","inlineStr");
                            writer.WriteStartElement("is",X.NamespaceName);writer.WriteStartElement("t",X.NamespaceName);
                            writer.WriteAttributeString("xml","space","http://www.w3.org/XML/1998/namespace","preserve");
                            // Inline text, never formula injection.
                            writer.WriteString(rows[i][j]);writer.WriteEndElement();writer.WriteEndElement();writer.WriteEndElement();
                        }
                        writer.WriteEndElement();
                    }
                    writer.WriteEndElement();writer.WriteEndElement();
                }
            }
        }
        static XDocument Xml(ZipArchive z,string path)
        {
            var e=z.GetEntry(path);if(e==null)throw new IOException("Элемент XLSX отсутствует: "+path);
            if(e.Length>64L*1024*1024)throw new IOException("Слишком большой XML в XLSX.");
            using(var stream=e.Open())using(var r=XmlReader.Create(stream,new XmlReaderSettings{DtdProcessing=DtdProcessing.Prohibit,XmlResolver=null,MaxCharactersInDocument=64000000}))return XDocument.Load(r);
        }
        static string CsvField(string s)
        {
            if(s==null)return "";
            // CSV opened in spreadsheets: prevent text becoming executable formula.
            if(s.Length>0&&("=@+-\t\r".IndexOf(s[0])>=0)){
                double number;
                if(!Double.TryParse(s,NumberStyles.Float,CultureInfo.InvariantCulture,out number))s="'"+s;
            }
            return s.IndexOfAny(new[]{',','"','\r','\n'})>=0?"\""+s.Replace("\"","\"\"")+"\"":s;
        }
        static void XlsxCsv(string src,string output)
        {
            using(var fs=File.OpenRead(src))using(var z=new ZipArchive(fs,ZipArchiveMode.Read,false)){
                var workbook=Xml(z,"xl/workbook.xml");
                var first=workbook.Descendants(X+"sheet").FirstOrDefault();
                if(first==null)throw new IOException("В книге нет листов.");
                var id=(string)first.Attribute(Rel+"id");
                var rel=Xml(z,"xl/_rels/workbook.xml.rels").Descendants(Pkg+"Relationship").FirstOrDefault(r=>(string)r.Attribute("Id")==id);
                if(rel==null||(string)rel.Attribute("TargetMode")=="External")throw new IOException("Некорректная ссылка листа.");
                string target=(string)rel.Attribute("Target");
                if(String.IsNullOrEmpty(target)||target.Contains("..")||target.Contains("\\")||target.Contains(":"))throw new IOException("Некорректный путь листа.");
                target=target.StartsWith("/")?target.TrimStart('/'):"xl/"+target;
                var sheet=Xml(z,target);
                var shared=new string[0];if(z.GetEntry("xl/sharedStrings.xml")!=null)shared=Xml(z,"xl/sharedStrings.xml").Descendants(X+"si").Select(n=>String.Concat(n.Descendants(X+"t").Select(t=>t.Value))).ToArray();
                int count=0,current=1;
                using(var w=new StreamWriter(output,false,Utf8)){
                    foreach(var row in sheet.Descendants(X+"row")){
                        int num; if(!Int32.TryParse((string)row.Attribute("r"),out num))num=current;
                        if(num<current||num>MaxRows)throw new IOException("Некорректный номер строки.");
                        while(current<num){w.WriteLine();current++;}
                        var entries=new List<string>();
                        foreach(var c in row.Elements(X+"c")){
                            int col=ColIndex((string)c.Attribute("r")??"");
                            if(col<entries.Count||++count>MaxCells)throw new IOException("Некорректные ячейки.");
                            while(entries.Count<col)entries.Add("");
                            string type=(string)c.Attribute("t"),value=(string)c.Element(X+"v")??"";
                            if(type=="inlineStr")value=String.Concat(c.Descendants(X+"t").Select(t=>t.Value));
                            else if(type=="s"){int n;if(!Int32.TryParse(value,out n)||n<0||n>=shared.Length)throw new IOException("Некорректная строка XLSX.");value=shared[n];}
                            // cached values only; formulas never evaluated.
                            entries.Add(value);
                        }
                        w.WriteLine(String.Join(",",entries.Select(CsvField)));current++;
                    }
                }
            }
        }
    }
}
