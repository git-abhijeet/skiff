package local.personal.skiff;

import android.app.Activity;
import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

final class SkiffTheme {
    static final int BACKGROUND=Color.rgb(8,14,28),SURFACE=Color.rgb(18,29,48),BORDER=Color.rgb(37,53,79);
    static final int TEXT=Color.rgb(242,247,255),MUTED=Color.rgb(164,183,208),BLUE=Color.rgb(49,115,255),CYAN=Color.rgb(94,212,255),DANGER=Color.rgb(255,158,174);

    static int dp(Context context,float value){return Math.round(value*context.getResources().getDisplayMetrics().density);}
    static GradientDrawable surface(Context context,int color,int radius){
        GradientDrawable background=new GradientDrawable();background.setColor(color);background.setCornerRadius(dp(context,radius));return background;
    }
    static LinearLayout column(Context context){LinearLayout layout=new LinearLayout(context);layout.setOrientation(LinearLayout.VERTICAL);return layout;}
    static TextView text(Context context,String value,int size,int color,boolean bold){
        TextView view=new TextView(context);view.setText(value);view.setTextSize(size);view.setTextColor(color);
        view.setTypeface(Typeface.create(bold?"sans-serif-medium":"sans-serif",Typeface.NORMAL));
        view.setIncludeFontPadding(false);view.setLineSpacing(dp(context,3),1);return view;
    }
    static Button button(Context context,String label,boolean primary,Runnable action){
        Button button=new Button(context);button.setText(label);button.setTextSize(14);button.setAllCaps(false);
        int[][] states=new int[][]{new int[]{-android.R.attr.state_enabled},new int[]{android.R.attr.state_selected},new int[]{}};
        button.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));button.setTextColor(new ColorStateList(states,new int[]{0xFF7E96BA,TEXT,TEXT}));
        button.setMinHeight(dp(context,50));button.setMinimumHeight(dp(context,50));button.setMinWidth(0);button.setMinimumWidth(0);
        button.setPadding(dp(context,12),dp(context,10),dp(context,12),dp(context,10));button.setBackgroundTintList(null);
        GradientDrawable shape=surface(context,primary?BLUE:SURFACE,14);shape.setColor(new ColorStateList(states,new int[]{primary?0xFF183456:0xFF10192A,primary?BLUE:0xFF193456,primary?BLUE:SURFACE}));if(!primary)shape.setStroke(dp(context,1),BORDER);
        button.setBackground(new RippleDrawable(ColorStateList.valueOf(0x28FFFFFF),shape,null));
        button.setStateListAnimator(null);button.setOnClickListener(view->action.run());return button;
    }
    static LinearLayout card(Context context){
        LinearLayout card=column(context);int padding=dp(context,18);card.setPadding(padding,padding,padding,padding);
        GradientDrawable background=surface(context,SURFACE,22);background.setStroke(dp(context,1),BORDER);card.setBackground(background);return card;
    }
    static void add(LinearLayout parent,View child,int top){
        LinearLayout.LayoutParams layout=new LinearLayout.LayoutParams(-1,-2);layout.topMargin=dp(parent.getContext(),top);parent.addView(child,layout);
    }
    static void install(Activity activity,View root,int padding){
        activity.getWindow().setDecorFitsSystemWindows(false);
        activity.getWindow().setStatusBarColor(Color.TRANSPARENT);activity.getWindow().setNavigationBarColor(BACKGROUND);
        WindowInsetsController controller=activity.getWindow().getInsetsController();
        if(controller!=null)controller.setSystemBarsAppearance(0,WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS|WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS);
        GradientDrawable background=new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,new int[]{Color.rgb(13,25,47),BACKGROUND});root.setBackground(background);
        root.setOnApplyWindowInsetsListener((view,insets)->{
            Insets bars=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());
            int space=dp(activity,padding);view.setPadding(space+bars.left,space+bars.top,space+bars.right,space+bars.bottom);return insets;
        });
        root.requestApplyInsets();
    }
}
