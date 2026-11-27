<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8" omit-xml-declaration="yes" indent="no"/>

  <xsl:template match="/richBody">
    <html><head><meta charset="utf-8"/></head><body><xsl:apply-templates/></body></html>
  </xsl:template>

  <xsl:template match="list">
    <xsl:element name="{@kind}"><xsl:apply-templates/></xsl:element>
  </xsl:template>

  <xsl:template match="line">
    <xsl:variable name="element">
      <xsl:choose>
        <xsl:when test="parent::list">li</xsl:when>
        <xsl:when test="@heading"><xsl:value-of select="concat('h', @heading)"/></xsl:when>
        <xsl:otherwise>p</xsl:otherwise>
      </xsl:choose>
    </xsl:variable>
    <xsl:element name="{$element}">
      <xsl:choose>
        <xsl:when test="run[string-length(.) &gt; 0]"><xsl:apply-templates select="run"/></xsl:when>
        <xsl:otherwise><br/></xsl:otherwise>
      </xsl:choose>
    </xsl:element>
  </xsl:template>

  <xsl:template match="run">
    <xsl:choose>
      <xsl:when test="@href">
        <a href="{@href}"><xsl:call-template name="style-run"><xsl:with-param name="styles" select="@styles"/></xsl:call-template></a>
      </xsl:when>
      <xsl:otherwise>
        <xsl:call-template name="style-run"><xsl:with-param name="styles" select="@styles"/></xsl:call-template>
      </xsl:otherwise>
    </xsl:choose>
  </xsl:template>

  <xsl:template name="style-run">
    <xsl:param name="styles"/>
    <xsl:choose>
      <xsl:when test="string-length($styles)">
        <xsl:element name="{substring-before(concat($styles, ' '), ' ')}">
          <xsl:call-template name="style-run">
            <xsl:with-param name="styles" select="substring-after($styles, ' ')"/>
          </xsl:call-template>
        </xsl:element>
      </xsl:when>
      <xsl:otherwise><xsl:call-template name="line-breaks"><xsl:with-param name="text" select="."/></xsl:call-template></xsl:otherwise>
    </xsl:choose>
  </xsl:template>

  <xsl:template name="line-breaks">
    <xsl:param name="text"/>
    <xsl:choose>
      <xsl:when test="contains($text, '&#10;')">
        <xsl:value-of select="substring-before($text, '&#10;')"/><br/>
        <xsl:call-template name="line-breaks"><xsl:with-param name="text" select="substring-after($text, '&#10;')"/></xsl:call-template>
      </xsl:when>
      <xsl:otherwise><xsl:value-of select="$text"/></xsl:otherwise>
    </xsl:choose>
  </xsl:template>
</xsl:stylesheet>
