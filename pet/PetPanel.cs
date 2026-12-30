// One on-demand WinForms control. It borrows images from the panel's cache.
// Button coordinates, hit tests and rendering use the same logical canvas.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public sealed class PetPanelView : Control {
    public const int DesignWidth = 460, DesignHeight = 584;
    public event EventHandler Chosen;
    public string Command { get; private set; }
    public string Headline, Status;
    public Image Hero;
    public string Character="fish";
    public string[] Commands { get { return items.ConvertAll(x => x.Id).ToArray(); } }

    sealed class Item {
        public string Kind, Id, Text;
        public Rectangle Bounds;
        public Image Art;
        public bool Selected;
    }
    readonly List<Item> items = new List<Item>();
    readonly Dictionary<int, Font> fonts = new Dictionary<int, Font>();
    readonly StringFormat center = new StringFormat {
        LineAlignment=StringAlignment.Center, Alignment=StringAlignment.Center,
        FormatFlags=StringFormatFlags.NoWrap, Trimming=StringTrimming.EllipsisCharacter
    };
    readonly StringFormat left = new StringFormat {
        LineAlignment=StringAlignment.Center, Alignment=StringAlignment.Near,
        FormatFlags=StringFormatFlags.NoWrap, Trimming=StringTrimming.EllipsisCharacter
    };
    static Color Hex(int code) { return Color.FromArgb(255,Color.FromArgb(code)); }
    static readonly Color Ink=Hex(0x222640), Sub=Hex(0x616981), Line=Hex(0xe2e5ef), Paper=Hex(0xf7f8fc);
    Color Theme(int fish, int dragon, int hajimi) {
        return Hex(Character == "hajimi" ? hajimi : Character == "dragon" ? dragon : fish);
    }
    Color Accent { get { return Theme(0x186dbc,0x7253ce,0x05776f); } }
    Color Wash { get { return Theme(0xe6f3ff,0xf1edff,0xe1f8f2); } }
    string hover="", pressed="", keyboard="";
    bool moving;
    Point origin, anchor;
    public PetPanelView() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        AccessibleName="桌宠面板";
        Size=new Size(DesignWidth, DesignHeight);
        Dock=DockStyle.Fill;
    }
    public void ResetItems() { items.Clear(); hover=pressed=keyboard=""; Cursor=Cursors.Default; }
    public void Add(string kind,string id,string text,int x,int y,int w,int h,bool selected,Image art) {
        items.Add(new Item { Kind=kind, Id=id, Text=text, Bounds=new Rectangle(x,y,w,h), Selected=selected, Art=art });
    }
    public Rectangle Area(string id) {
        foreach(var it in items) if(it.Id==id) return it.Bounds;
        return Rectangle.Empty;
    }
    // For maximized text sizes the caller may cap the physical size to the monitor.
    Point Logical(Point p) {
        return new Point(p.X * DesignWidth / Math.Max(1,Width),p.Y * DesignHeight / Math.Max(1,Height));
    }
    public string Hit(Point point) {
        var p=Logical(point);
        foreach(var it in items) if (it.Id.Length>0 && it.Bounds.Contains(p)) return it.Id;
        return "";
    }
    public void Choose(string id) {
        if (string.IsNullOrEmpty(id) || Area(id).IsEmpty) return;
        Command=id;
        Chosen?.Invoke(this, EventArgs.Empty);
    }
    protected override void OnMouseDown(MouseEventArgs e) {
        base.OnMouseDown(e);
        if(e.Button!=MouseButtons.Left) return;
        pressed=Hit(e.Location);
        if(pressed.Length==0 && Logical(e.Location).Y<120) {
            moving=true; origin=MousePosition; anchor=FindForm().Location;
        }
        Capture=true;
        Invalidate();
    }
    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        if(moving && Capture) {
            var f=FindForm();
            var m=MousePosition;
            var a=Screen.FromPoint(m).WorkingArea;
            f.Location=new Point(Math.Max(a.Left,Math.Min(a.Right-f.Width,anchor.X+m.X-origin.X)),
                Math.Max(a.Top,Math.Min(a.Bottom-f.Height,anchor.Y+m.Y-origin.Y)));
            return;
        }
        string id=Hit(e.Location);
        if(id!=hover) { hover=id; Invalidate(); }
        Cursor=id.Length!=0 ? Cursors.Hand : Logical(e.Location).Y<120 ? Cursors.SizeAll : Cursors.Default;
    }
    protected override void OnMouseUp(MouseEventArgs e) {
        if(e.Button==MouseButtons.Left) {
            var id=Hit(e.Location);
            bool act=!moving && id==pressed;
            moving=false; pressed=""; Capture=false; Invalidate();
            if(act) Choose(id);
        }
        base.OnMouseUp(e);
    }
    protected override void OnMouseCaptureChanged(EventArgs e) {
        if (!Capture && MouseButtons==MouseButtons.Left) { pressed=""; moving=false; Invalidate(); }
        base.OnMouseCaptureChanged(e);
    }
    protected override void OnMouseLeave(EventArgs e) {
        hover=""; Invalidate(); base.OnMouseLeave(e);
    }
    public bool HandleKey(Keys key) {
        if(key==Keys.Escape) { Choose("close"); return true; }
        if(key==Keys.Enter || key==Keys.Space) { Choose(keyboard); return true; }
        int d=key==Keys.Right || key==Keys.Down || key==Keys.Tab ? 1 :
              key==Keys.Left || key==Keys.Up || key==(Keys.Shift|Keys.Tab) ? -1 : 0;
        if(d==0) return false;
        int i=items.FindIndex(t=>t.Id==keyboard && keyboard.Length>0);
        if(i<0 && d<0) i=0;
        for(int n=0;n<items.Count;n++) {
            i=(i+d+items.Count)%items.Count;
            if(items[i].Id.Length>0) {keyboard=items[i].Id; break;}
        }
        Invalidate(); return true;
    }
    protected override void Dispose(bool disposing) {
        if(disposing) {
            foreach(var f in fonts.Values) f.Dispose();
            fonts.Clear(); center.Dispose(); left.Dispose(); items.Clear(); Hero=null;
        }
        base.Dispose(disposing);
    }

    Font Face(int px,bool bold) {
        int k=bold?-px:px;
        if(!fonts.TryGetValue(k,out Font font)) {
            font=new Font("Microsoft YaHei UI",px,bold?FontStyle.Bold:FontStyle.Regular,GraphicsUnit.Pixel);
            fonts.Add(k,font);
        }
        return font;
    }
    void Label(Graphics g,string label,RectangleF r,int px,Color color,bool bold=false,bool alignLeft=false) {
        using(var ink=new SolidBrush(color)) g.DrawString(label,Face(px,bold),ink,r,alignLeft?left:center);
    }
    static void Round(Graphics g,RectangleF r,float radius,Color fill,Color outline=default(Color),float thickness=1,bool dash=false) {
        float d=Math.Min(radius*2,Math.Min(r.Width,r.Height));
        using(var p=new GraphicsPath()) {
            p.AddArc(r.X,r.Y,d,d,180,90);
            p.AddArc(r.Right-d,r.Y,d,d,270,90);
            p.AddArc(r.Right-d,r.Bottom-d,d,d,0,90);
            p.AddArc(r.X,r.Bottom-d,d,d,90,90);
            p.CloseFigure();
            if(fill.A!=0) using(var brush=new SolidBrush(fill)) g.FillPath(brush,p);
            if(outline.A!=0) using(var pen=new Pen(outline,thickness)) {
                if(dash) pen.DashStyle=DashStyle.Dash;
                g.DrawPath(pen,p);
            }
        }
    }
    static void Dot(Graphics g,Color c,float x,float y,float r) {
        using(var b=new SolidBrush(c)) g.FillEllipse(b,x-r,y-r,2*r,2*r);
    }
    static void Star(Graphics g,float x,float y,float r,Color c) {
        using(var b=new SolidBrush(c)) g.FillPolygon(b,new PointF[] {
            new PointF(x-r,y),new PointF(x-r*.28f,y-r*.28f),new PointF(x,y-r),new PointF(x+r*.28f,y-r*.28f),
            new PointF(x+r,y),new PointF(x+r*.28f,y+r*.28f),new PointF(x,y+r),new PointF(x-r*.28f,y+r*.28f)});
    }
    static void Icon(Graphics g,string id,Color c,int x,int y) {
        using(var p=new Pen(c,1.8f)) {
            p.StartCap=p.EndCap=LineCap.Round; p.LineJoin=LineJoin.Round;
            switch(id) {
                case "close": g.DrawLine(p,x-5,y-5,x+5,y+5); g.DrawLine(p,x-5,y+5,x+5,y-5); break;
                case "check": g.DrawLines(p,new[]{new Point(x-4,y),new Point(x-1,y+3),new Point(x+4,y-3)}); break;
                case "left": case "right":
                    int k=id=="left"?-1:1;
                    g.DrawLines(p,new[]{new Point(x-2*k,y-5),new Point(x+3*k,y),new Point(x-2*k,y+5)}); break;
                case "looks":
                    for(int i=0;i<4;i++) Round(g,new RectangleF(x-8+(i%2)*9,y-8+(i/2)*9,6,6),2,Color.Transparent,c,1.6f);
                    break;
                case "actions":
                    g.DrawEllipse(p,x-8,y-8,16,16);
                    using(var b=new SolidBrush(c)) g.FillPolygon(b,new[]{new Point(x-2,y-4),new Point(x+4,y),new Point(x-2,y+4)});
                    break;
                case "settings":
                    for(int i=0;i<3;i++) {
                        int cy=y-6+i*6,cx=i==1?x+3:x-3;
                        g.DrawLine(p,x-8,cy,x+8,cy); Dot(g,c,cx,cy,2.6f); Dot(g,Color.White,cx,cy,1);
                    }
                    break;
                case "dice":
                    Round(g,new Rectangle(x-14,y-14,28,28),7,Color.White,c,2);
                    for(int i=0;i<4;i++) Dot(g,c,x-7+(i%2)*14,y-7+(i/2)*14,2);
                    Dot(g,c,x,y,2); break;
            }
        }
    }
    void PaintHead(Graphics g) {
        var header=new Rectangle(0,0,DesignWidth,124);
        using(var b=new LinearGradientBrush(header,Theme(0xcfeaff,0xe1d8ff,0xc0f1e5),Hex(0xfafaff),14f))
            g.FillRectangle(b,header);
        Dot(g,Color.FromArgb(155,Color.White),76,64,52);
        Star(g,19,41,7,Color.White); Star(g,120,24,6,Hex(0xffb955));
        Star(g,129,89,7,Color.White); Star(g,31,104,5,Accent);
        if(Hero!=null) {
            // Narrow portraits and square thumbnails share the same header.
            float scale=114f/Math.Max(Hero.Width,Hero.Height);
            float w=Hero.Width*scale, h=Hero.Height*scale;
            g.DrawImage(Hero,new RectangleF(75-w/2,62-h/2,w,h));
        }
        Label(g,Headline,new RectangleF(148,20,150,38),23,Ink,true,true);
        Round(g,new RectangleF(304,25,84,28),14,Color.FromArgb(205,Color.White));
        Dot(g,Status=="等你回复"?Hex(0xec9e36):Status=="工作中"?Accent:Hex(0x28ad87),319,39,4);
        Label(g,Status,new RectangleF(324,24,61,29),12,Sub,true);
        Round(g,new RectangleF(148,67,240,38),11,Color.FromArgb(210,Color.White));
        using(var b=new SolidBrush(Color.White)) g.FillRectangle(b,0,124,DesignWidth,51);
        using(var p=new Pen(Line)) g.DrawLine(p,0,175,DesignWidth,175);
    }
    void PaintItem(Graphics g,Item item) {
        var b=item.Bounds;
        string id=item.Id, text=item.Text;
        int x=b.Left, y=b.Top, w=b.Width, h=b.Height, cx=x+w/2, cy=y+h/2;
        bool hot=id!="" && (id==hover || id==pressed);
        bool on=item.Selected;
        Color label=on || hot ? Accent : Ink;
        Color fill=on?Wash:hot?Hex(0xf0f3fd):Color.White;
        switch(item.Kind) {
            case "close":
                Round(g,b,14,hot?Wash:Color.FromArgb(185,Color.White));
                Icon(g,"close",hot?Accent:Sub,cx,cy); break;
            case "switch":
                Round(g,b,9,on?Accent:hot?Wash:Color.Transparent);
                Label(g,text,b,14,on?Color.White:Sub,true); break;
            case "tab":
                Icon(g,id,on || hot?Accent:Sub,cx-25,cy);
                Label(g,text,new Rectangle(cx-9,y,45,h),15,on || hot?Accent:Sub,true);
                if(on) Round(g,new Rectangle(cx-34,b.Bottom-3,68,3),1.5f,Accent);
                break;
            case "group":
                Round(g,b,10,on?Wash:hot?Color.White:Color.Transparent,on?Color.FromArgb(86,Accent):Color.Transparent);
                Label(g,text,b,14,on || hot?Accent:Sub,on);
                break;
            case "previous": case "next":
                Round(g,b,9,hot?Wash:Color.White,Line);
                Icon(g,item.Kind=="previous"?"left":"right",id==""?Line:Accent,cx,cy); break;
            case "shuffle":
                Round(g,b,14,hot?Wash:Color.FromArgb(112,Color.White),Color.FromArgb(120,Accent),1,true);
                Icon(g,"dice",Accent,cx,cy-11);
                Label(g,text,new Rectangle(x,cy+8,w,26),13,Accent,true); break;
            case "look": case "action":
                Round(g,b,13,fill,on || hot?Accent:Line,on?2:1);
                if(item.Art!=null) {
                    float scale=Math.Min((w-8f)/item.Art.Width,(h-32f)/item.Art.Height);
                    int imageW=(int)Math.Round(item.Art.Width*scale), imageH=(int)Math.Round(item.Art.Height*scale);
                    g.DrawImage(item.Art,new Rectangle(cx-imageW/2,y+(h-24-imageH)/2,imageW,imageH));
                } else Icon(g,"looks",Sub,cx,cy-10);
                Label(g,text,new Rectangle(x+2,b.Bottom-28,w-4,24),w<95?(text.Length>5?11:12):14,label,on);
                if(on) {
                    Dot(g,Accent,b.Right-13,y+13,9); Icon(g,"check",Color.White,b.Right-13,y+13);
                }
                if(hot && item.Kind=="action") {
                    Dot(g,Accent,b.Right-13,y+13,9);
                    using(var brush=new SolidBrush(Color.White))
                        g.FillPolygon(brush,new[]{new Point(b.Right-15,y+9),new Point(b.Right-15,y+17),new Point(b.Right-9,y+13)});
                }
                break;
            case "toggle": case "bind":
                Round(g,b,12,hot?Wash:Color.White,hot?Color.FromArgb(95,Accent):Line);
                var parts=text.Split('|');
                Label(g,parts[0],new Rectangle(x+16,y+4,w-92,24),14,Ink,true,true);
                if(parts.Length>1) Label(g,parts[1],new Rectangle(x+16,y+25,w-78,23),12,Sub,false,true);
                if(item.Kind=="bind") Icon(g,"right",Accent,b.Right-24,cy);
                else {
                    Round(g,new Rectangle(b.Right-58,cy-12,42,24),12,on?Accent:Hex(0xc3c9d8));
                    Dot(g,Color.White,on?b.Right-28:b.Right-46,cy,9);
                }
                break;
            case "setting":
                Round(g,b,12,Color.White,Line);
                Label(g,text,new Rectangle(x+16,y,104,h),14,Ink,true,true); break;
            case "choice": case "percent":
                Round(g,b,9,on?Accent:hot?Wash:Color.White,on?Accent:Line);
                Label(g,text,b,13,on?Color.White:label,true); break;
            case "note":
                Label(g,text,b,13,Sub); break;
        }
        if(id.Length>0 && id==keyboard) Round(g,Rectangle.Inflate(b,-3,-3),8,Color.Transparent,Ink,1,true);
    }
    protected override void OnPaint(PaintEventArgs e) {
        var g=e.Graphics;
        g.Clear(Paper);
        var saved=g.Save();
        try {
            g.ScaleTransform(Width/(float)DesignWidth,Height/(float)DesignHeight);
            g.SmoothingMode=SmoothingMode.AntiAlias;
            g.TextRenderingHint=TextRenderingHint.AntiAlias;
            g.InterpolationMode=InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode=PixelOffsetMode.HighQuality;
            PaintHead(g);
            foreach(var item in items) PaintItem(g,item);
            using(var pen=new Pen(Hex(0xd0d4e3))) g.DrawRectangle(pen,0,0,DesignWidth-1,DesignHeight-1);
        } finally { g.Restore(saved); }
    }

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr window,int attr,ref int value,int size);
    public static void TryRoundWindow(IntPtr handle) {
        // Win11 supplies a native corner mask. Older desktops keep a rectangular frame.
        int value=2;
        try { DwmSetWindowAttribute(handle,33,ref value,4); }
        catch(DllNotFoundException) {} catch(EntryPointNotFoundException) {}
    }
}
