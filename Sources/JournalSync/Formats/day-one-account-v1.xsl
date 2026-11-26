<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8"/>
  <xsl:template match="/jsonEntries">
    <dayOne><xsl:apply-templates select="object"/></dayOne>
  </xsl:template>
  <xsl:template match="object">
    <entry id="{field[@name='id']}">
      <xsl:if test="field[@name='date']"><xsl:attribute name="date"><xsl:value-of select="field[@name='date']"/></xsl:attribute></xsl:if>
      <xsl:if test="field[@name='user_edit_date']"><xsl:attribute name="modified"><xsl:value-of select="field[@name='user_edit_date']"/></xsl:attribute></xsl:if>
      <xsl:if test="field[@name='title']"><title><xsl:value-of select="field[@name='title']"/></title></xsl:if>
      <text><xsl:value-of select="field[@name='body']"/></text>
      <xsl:if test="field[@name='starred']"><starred><xsl:value-of select="field[@name='starred']"/></starred></xsl:if>
      <xsl:copy-of select="native"/>
    </entry>
  </xsl:template>
</xsl:stylesheet>
